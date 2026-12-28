import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class ProjectViewModel: ObservableObject {
    @Published var project = BookProject()
    @Published var selectedID: UUID?
    @Published var filter = PageFilter.all
    @Published var connection = "未確認"
    @Published var error: String?
    @Published var isRunning = false
    @Published var elapsedPerPage: Double?
    @Published var packageURL: URL?
    private var store: ProjectStore?
    private var task: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var accessURLs: [URL] = []
    private var saveTask: Task<Void, Never>?
    private var onlyPageID: UUID?
    @Published private(set) var pauseRequested = false
    private let recognize: @Sendable (OCRPage, OCRSettings) async throws -> OCRResponse
    init(recognize: @escaping @Sendable (OCRPage, OCRSettings) async throws -> OCRResponse = { try await LMStudioClient().recognize(page: $0, settings: $1) }) {
        self.recognize = recognize
    }

    enum PageFilter: String, CaseIterable, Identifiable {
        case all = "すべて", pending = "未処理", completed = "処理済み", review = "要確認", failed = "エラー"
        var id: String { rawValue }
    }
    var filteredPages: [OCRPage] {
        project.pages.filter { page in
            switch filter {
            case .all: true
            case .pending: page.status == .pending || page.status == .processing
            case .completed: page.status == .completed
            case .review: page.needsReview
            case .failed: page.status == .failed
            }
        }
    }
    var selectedIndex: Int? { project.pages.firstIndex { $0.id == selectedID } }
    var completedCount: Int { project.pages.filter { $0.status == .completed }.count }
    var remainingCount: Int { project.pages.filter { $0.status == .pending }.count }

    func newProject() {
        guard !isRunning else { error = "処理を一時停止してから切り替えてください。"; return }
        guard prepareForSwitch() else { return }
        pause(); releaseAccess()
        project = BookProject(); selectedID = nil; store = nil; packageURL = nil
    }
    func openPanel() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(filenameExtension: "aozoraocr") ?? .package]; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ url: URL) {
        guard !isRunning else { error = "処理を一時停止してから開いてください。"; return }
        do {
            let newStore = try ProjectStore(url: url)
            var loaded = try newStore.load(BookProject.self)
            guard prepareForSwitch() else { return }
            pause(); releaseAccess()
            for index in loaded.pages.indices {
                if loaded.pages[index].status == .processing { loaded.pages[index].status = .pending }
                if let bookmark = loaded.pages[index].bookmark, let resolved = try? SourceBookmark.resolve(bookmark) {
                    loaded.pages[index].sourceURL = resolved.url
                    if resolved.url.startAccessingSecurityScopedResource() { accessURLs.append(resolved.url) }
                    if resolved.stale { loaded.pages[index].bookmark = try? SourceBookmark.make(for: resolved.url) }
                }
            }
            store = newStore; packageURL = url; project = loaded; selectedID = loaded.pages.first?.id
            saveNow()
        } catch { self.error = error.localizedDescription }
    }
    private func prepareForSwitch() -> Bool {
        if store != nil { return saveNow() }
        guard !project.pages.isEmpty || !project.title.isEmpty || !project.author.isEmpty else { return true }
        saveAs()
        return store != nil
    }
    func saveAs() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension: "aozoraocr") ?? .package]; panel.nameFieldStringValue = (project.title.isEmpty ? "新規プロジェクト" : project.title) + ".aozoraocr"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let newStore = try ProjectStore(url: url, create: true); try newStore.save(project); store = newStore; packageURL = url }
        catch { self.error = error.localizedDescription }
    }
    @discardableResult func saveNow() -> Bool {
        guard let store else { return false }
        do { try store.save(project); return true } catch { self.error = error.localizedDescription; return false }
    }
    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { try? await Task.sleep(for: .milliseconds(400)); guard !Task.isCancelled else { return }; saveNow() }
    }
    func flush() { saveTask?.cancel(); saveNow() }
    private func releaseAccess() { accessURLs.forEach { $0.stopAccessingSecurityScopedResource() }; accessURLs.removeAll() }
    func addImages() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowedContentTypes = [.jpeg, .png, .folder]
        if panel.runModal() == .OK { importURLs(panel.urls) }
    }
    func importURLs(_ urls: [URL]) {
        guard !isRunning else { error = "処理を一時停止してから画像を追加してください。"; return }
        let projectID = project.id
        Task {
            do {
                var added = try await Task.detached { try ImageProcessor().importPages(urls: urls) }.value
                guard project.id == projectID else { return }
                for i in added.indices { added[i].order = project.pages.count + i; if added[i].needsReview && !added[i].reviewReasons.contains("image") { added[i].reviewReasons.append("image") } }
                project.pages.append(contentsOf: added)
                if selectedID == nil { selectedID = added.first?.id }
                scheduleSave()
            } catch { self.error = error.localizedDescription }
        }
    }
    func checkConnection() {
        connection = "確認中"
        Task {
            do { let models = try await LMStudioClient().checkConnection(settings: project.settings); connection = models.contains(project.settings.model) ? "接続済み" : "モデル未ロード" }
            catch { connection = "未接続"; self.error = error.localizedDescription }
        }
    }
    func start(only id: UUID? = nil) {
        guard !isRunning else { return }
        if store == nil { saveAs(); guard store != nil else { return } }
        onlyPageID = id
        pauseRequested = false
        isRunning = true
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "OCR処理中")
        task = Task { await runQueue() }
    }
    func pause() { pauseRequested = true }
    func cancel() { task?.cancel() }
    private func endActivity() { if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil } }
    private func runQueue() async {
        defer { for i in project.pages.indices where project.pages[i].status == .processing { project.pages[i].status = .pending }; isRunning = false; pauseRequested = false; endActivity(); saveNow() }
        while !Task.isCancelled, !pauseRequested, let index = project.pages.firstIndex(where: { $0.status == .pending && (!$0.isProofread || $0.id == onlyPageID) && (onlyPageID == nil || $0.id == onlyPageID) }) {
            let id = project.pages[index].id
            project.pages[index].status = .processing; if !saveNow() { project.pages[index].status = .pending; break }
            let start = Date()
            do {
                let response = try await recognize(project.pages[index], project.settings)
                guard !Task.isCancelled, let i = project.pages.firstIndex(where: { $0.id == id }) else { break }
                if let result = response.result {
                    project.pages[i].result = result
                    project.pages[i].isProofread = false
                    project.pages[i].restoredTexts = []
                    project.pages[i].heldTexts = []
                    project.pages[i].excludedTexts = []
                    project.pages[i].reviewReasons.removeAll { $0 == "model" || $0 == "response" }
                }
                project.pages[i].rawResponse = response.rawResponse
                if response.needsReview { project.pages[i].reviewReasons.append(response.result == nil ? "response" : "model") }; project.pages[i].needsReview = project.pages[i].needsReview || response.needsReview; project.pages[i].status = .completed; project.pages[i].errorMessage = nil
                let duration = Date().timeIntervalSince(start); elapsedPerPage = elapsedPerPage.map { ($0 + duration) / 2 } ?? duration
            } catch {
                guard let i = project.pages.firstIndex(where: { $0.id == id }) else { continue }
                if Task.isCancelled { project.pages[i].status = .pending; break }
                if case LMStudioError.disconnected = error { project.pages[i].status = .pending; connection = "未接続"; self.error = "LM Studioとの接続が切れました。接続を確認して再開してください。"; saveNow(); break }
                if case LMStudioError.server = error { project.pages[i].status = .pending; self.error = error.localizedDescription; saveNow(); break }
                if case LMStudioError.modelMissing = error { project.pages[i].status = .pending; self.error = error.localizedDescription; saveNow(); break }
                project.pages[i].status = .failed; project.pages[i].errorMessage = error.localizedDescription
            }
            PageReview.assess(&project.pages)
            if !saveNow() { break }
        }
    }
    func retrySelected() { guard let i = selectedIndex else { return }; project.pages[i].status = .pending; project.pages[i].reviewConfirmed = false; scheduleSave() }
    func retryErrors() { for i in project.pages.indices where project.pages[i].status == .failed { project.pages[i].status = .pending }; scheduleSave() }
    func moveSelected(_ delta: Int) {
        guard let i = selectedIndex else { return }; let destination = i + delta
        guard project.pages.indices.contains(destination) else { return }
        project.pages.swapAt(i, destination)
        for n in project.pages.indices { project.pages[n].order = n }; scheduleSave()
    }
    func classifyCandidate(_ text: String, as disposition: String) {
        guard let i = selectedIndex else { return }
        project.pages[i].result?.runningHeaders.removeAll { $0 == text }
        if project.pages[i].result?.pageNumber == text { project.pages[i].result?.pageNumber = nil }
        project.pages[i].heldTexts.removeAll { $0 == text }
        project.pages[i].restoredTexts.removeAll { $0 == text }
        project.pages[i].excludedTexts.removeAll { $0 == text }
        switch disposition {
        case "保留": project.pages[i].heldTexts.append(text)
        case "復元": project.pages[i].restoredTexts.append(text)
        default: project.pages[i].excludedTexts.append(text)
        }
        project.pages[i].needsReview = disposition == "保留"; project.pages[i].reviewConfirmed = false
        scheduleSave()
    }
    func splitSelected() {
        guard let i = selectedIndex, project.pages[i].side == .single else { return }
        var right = project.pages[i]
        var left = right
        right.side = .right; right.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        left.id = UUID(); left.side = .left; left.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        right.status = .pending; right.result = nil; right.rawResponse = nil; right.isProofread = false
        left.status = .pending; left.result = nil; left.rawResponse = nil; left.isProofread = false
        project.pages[i] = right; project.pages.insert(left, at: i + 1)
        for n in project.pages.indices { project.pages[n].order = n }
        scheduleSave()
    }
    func mergeSelected() {
        guard let i = selectedIndex, project.pages[i].side != .single else { return }
        let other = project.pages.indices.first { $0 != i && project.pages[$0].sourceURL == project.pages[i].sourceURL && project.pages[$0].side != .single }
        guard let other, project.pages[i].result == nil, project.pages[other].result == nil else { return }
        project.pages[i].side = .single; project.pages[i].crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        project.pages.remove(at: other)
        for n in project.pages.indices { project.pages[n].order = n }
        scheduleSave()
    }
    func adjustSplit(_ value: Double) {
        guard let i = selectedIndex, project.pages[i].side != .single else { return }
        let source = project.pages[i].sourceURL
        for n in project.pages.indices where project.pages[n].sourceURL == source {
            if project.pages[n].side == .right { project.pages[n].crop.origin.x = value; project.pages[n].crop.size.width = 1 - value }
            if project.pages[n].side == .left { project.pages[n].crop.origin.x = 0; project.pages[n].crop.size.width = value }
        }
        scheduleSave()
    }
    func relinkFolder() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        for i in project.pages.indices {
            let url = folder.appendingPathComponent(project.pages[i].sourceURL.lastPathComponent)
            if FileManager.default.fileExists(atPath: url.path) { project.pages[i].sourceURL = url; project.pages[i].bookmark = try? SourceBookmark.make(for: url) }
        }
        scheduleSave()
    }
}
