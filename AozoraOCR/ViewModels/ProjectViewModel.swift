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
    @Published private(set) var isReconstructing = false
    @Published private(set) var reconstructionProgress = ""
    @Published var localModels = LocalModelConfiguration.load()
    @Published private(set) var engineState = InferenceEngineState.stopped
    @Published private(set) var isLoadingModel = false
    @Published private(set) var modelFileStatus = ""
    @Published var isManagingRuntime = false
    var runtimeOperationTask: Task<Void, Never>?
    private var modelLoadTask: Task<Void, Never>?
    var isBusy: Bool { isRunning || isReconstructing || isLoadingModel || isManagingRuntime }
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
    private let reconstruct: @Sendable (OCRPage) throws -> ParagraphReconstruction
    private let recognizeFurniture: @Sendable (OCRPage) throws -> [LayoutRegion]
    init(furniture: @escaping @Sendable (OCRPage) throws -> [LayoutRegion] = { try FurnitureRecognizer().recognize(page: $0) }, reconstruct: @escaping @Sendable (OCRPage) throws -> ParagraphReconstruction = { try ParagraphReconstructor.reconstruct(page: $0) }, recognize: @escaping @Sendable (OCRPage, OCRSettings) async throws -> OCRResponse = { try await OCRService().recognize(page: $0, settings: $1) }) {
        self.recognize = recognize
        self.reconstruct = reconstruct
        self.recognizeFurniture = furniture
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
            case .review: page.isReviewTarget
            case .failed: page.status == .failed
            }
        }
    }
    var selectedIndex: Int? { project.pages.firstIndex { $0.id == selectedID } }
    var completedCount: Int { project.pages.filter { $0.status == .completed }.count }
    var remainingCount: Int { project.pages.filter { $0.status == .pending }.count }
    var reviewCount: Int { project.pages.filter(\.isReviewTarget).count }

    enum ReviewDirection { case previous, next }

    private func reviewDestination(_ direction: ReviewDirection) -> UUID? {
        let pages = project.pages
        guard !pages.isEmpty else { return nil }
        guard let selectedIndex else {
            return (direction == .next ? pages : pages.reversed()).first(where: \.isReviewTarget)?.id
        }
        guard pages.count > 1 else { return nil }
        for offset in 1..<pages.count {
            let index = direction == .next
                ? (selectedIndex + offset) % pages.count
                : (selectedIndex - offset + pages.count) % pages.count
            if pages[index].isReviewTarget { return pages[index].id }
        }
        return nil
    }
    func canNavigateReview(_ direction: ReviewDirection) -> Bool {
        !isBusy && reviewDestination(direction) != nil
    }
    func navigateReview(_ direction: ReviewDirection) {
        guard !isBusy, let destination = reviewDestination(direction) else { return }
        if !filteredPages.contains(where: { $0.id == destination }) { filter = .all }
        selectedID = destination
    }
    var canConfirmSelected: Bool {
        guard !isBusy, let index = selectedIndex else { return false }
        let page = project.pages[index]
        return !page.reviewConfirmed && page.status == .completed && page.result != nil && !page.reviewReasons.contains("response")
    }
    func confirmSelected() {
        guard canConfirmSelected, let index = selectedIndex else { return }
        let next = filter == .review ? reviewDestination(.next) : nil
        project.pages[index].reviewConfirmed = true
        project.pages[index].needsReview = false
        if filter == .review { selectedID = next }
        scheduleSave()
    }

    func newProject() {
        guard !isBusy else { error = "処理を終えてから切り替えてください。"; return }
        guard prepareForSwitch() else { return }
        pause(); releaseAccess()
        project = BookProject(); selectedID = nil; store = nil; packageURL = nil
    }
    func openPanel() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(filenameExtension: "aozoraocr") ?? .package]; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ url: URL) {
        guard !isBusy else { error = "処理を終えてから開いてください。"; return }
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
        guard !isBusy else { error = "処理を終えてから保存先を変更してください。"; return }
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
        guard !isBusy else { error = "処理を終えてから画像を追加してください。"; return }
        let projectID = project.id
        let startingIndex = Set(project.pages.map(\.sourceURL)).count
        Task {
            do {
                var added = try await Task.detached {
                    let imported = try ImageProcessor().importPages(urls: urls)
                    return PageTypeClassifier.classifyImported(imported, startingIndex: startingIndex)
                }.value
                guard project.id == projectID else { return }
                for i in added.indices { added[i].order = project.pages.count + i; if added[i].needsReview && added[i].reviewReasons.isEmpty { added[i].reviewReasons.append("image") } }
                project.pages.append(contentsOf: added)
                if selectedID == nil { selectedID = added.first?.id }
                scheduleSave()
            } catch { self.error = error.localizedDescription }
        }
    }
    func inspectLocalModels() {
        do {
            let urls = try localModels.resolve()
            try LocalModelConfiguration.validateGGUF(urls.model)
            try LocalModelConfiguration.validateGGUF(urls.projector)
            modelFileStatus = "モデルファイルを検出済み"
        } catch { modelFileStatus = error.localizedDescription }
    }
    func observeInferenceState() async {
        inspectLocalModels()
        while !Task.isCancelled {
            engineState = await LocalInferenceEngine.shared.currentState()
            if project.settings.backend == .embedded { connection = engineState.rawValue }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        }
    }
    func selectLocalModel(projector: Bool) {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        panel.message = projector ? "画像認識用のmmproj GGUFを選択してください。" : "Muse Glimmerのモデル本体GGUFを選択してください。"
        if panel.runModal() == .OK, let url = panel.url {
            localModels.select(url, projector: projector); localModels.save(); inspectLocalModels()
            Task { await LocalInferenceEngine.shared.stop() }
        }
    }
    func inferenceBackendChanged() {
        Task { await LocalInferenceEngine.shared.stop() }
        connection = project.settings.backend == .embedded ? "停止中" : "未確認"
        scheduleSave()
    }
    func releaseLocalModel() {
        guard !isBusy else { return }
        Task { await LocalInferenceEngine.shared.stop() }
    }
    func checkConnection() {
        guard !isBusy else { return }
        if project.settings.backend == .embedded {
            isLoadingModel = true
            localModels.save()
            let config = localModels
            modelLoadTask = Task {
                defer { isLoadingModel = false; modelLoadTask = nil }
                do { try await RuntimeManager.shared.load(config: config, settings: project.settings) }
                catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        } else {
            connection = "確認中"
            let settings = project.settings
            Task {
                do {
                    let models = try await OCRClient().checkConnection(settings: settings)
                    if project.settings == settings { connection = models.contains(settings.model) ? "接続済み" : "モデル未ロード" }
                } catch { if project.settings == settings { connection = "未接続"; self.error = error.localizedDescription } }
            }
        }
    }
    func start(only id: UUID? = nil) {
        guard !isBusy else { return }
        if store == nil { saveAs(); guard store != nil else { return } }
        onlyPageID = id
        pauseRequested = false
        isRunning = true
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "OCR処理中")
        task = Task { await runQueue() }
    }
    func pause() { pauseRequested = true }
    func cancel() { task?.cancel(); modelLoadTask?.cancel(); runtimeOperationTask?.cancel() }
    private func endActivity() { if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil } }
    private func runQueue() async {
        defer { for i in project.pages.indices where project.pages[i].status == .processing { project.pages[i].status = .pending }; isRunning = false; pauseRequested = false; endActivity(); saveNow() }
        while !Task.isCancelled, !pauseRequested, let index = project.pages.firstIndex(where: { $0.status == .pending && ((!$0.isProofread && !$0.reviewConfirmed) || $0.id == onlyPageID) && (onlyPageID == nil || $0.id == onlyPageID) }) {
            let id = project.pages[index].id
            project.pages[index].status = .processing; if !saveNow() { project.pages[index].status = .pending; break }
            let start = Date()
            do {
                let response = try await recognize(project.pages[index], project.settings)
                guard !Task.isCancelled, let i = project.pages.firstIndex(where: { $0.id == id }) else { break }
                var reconstruction: ParagraphReconstruction?
                var reconstructionError: Error?
                if let result = response.result, result.illustrations?.isEmpty != false, project.pages[i].illustrations.isEmpty, !project.pages[i].isProofread, !project.pages[i].reviewConfirmed,
                   (project.pages[i].pageTypeOverride ?? project.pages[i].suggestedPageType ?? result.pageType) == .body {
                    var candidate = project.pages[i]; candidate.result = result; candidate.result?.pageType = .body
                    let input = candidate
                    let worker = reconstruct
                    do { reconstruction = try await Task.detached(priority: .utility) { try worker(input) }.value }
                    catch { reconstructionError = error }
                }
                guard !Task.isCancelled, let i = project.pages.firstIndex(where: { $0.id == id }) else { break }
                if let result = response.result {
                    let old = project.pages[i].result
                    let oldCandidates = Set((old?.runningHeaders ?? []) + [old?.pageNumber].compactMap { $0 })
                    let manualHeld = project.pages[i].heldTexts.filter { !oldCandidates.contains($0) }
                    let decisions = Set(manualHeld + project.pages[i].restoredTexts + project.pages[i].excludedTexts)
                    var updated = reconstruction?.result ?? result
                    updated.pageType = result.pageType
                    updated.runningHeaders.removeAll { decisions.contains($0) }
                    if let number = updated.pageNumber, decisions.contains(number) { updated.pageNumber = nil }
                    // Automatic illustration detection must never erase existing text or corrections.
                    let preserveText = project.pages[i].isProofread || project.pages[i].reviewConfirmed ||
                        (result.pageType == .illustration && result.blocks.isEmpty && old?.blocks.isEmpty == false)
                    if preserveText, let old {
                        updated.blocks = old.blocks
                        updated.continuesFromPreviousPage = old.continuesFromPreviousPage
                        updated.continuesToNextPage = old.continuesToNextPage
                    }
                    project.pages[i].registerIllustrations(from: result)
                    project.pages[i].result = updated
                    project.pages[i].isProofread = preserveText
                    project.pages[i].heldTexts = manualHeld
                    project.pages[i].reviewReasons.removeAll { $0 == "model" || $0 == "response" }
                }
                if let reconstruction {
                    project.pages[i].reviewReasons.removeAll { $0 == "paragraph" }
                    if reconstruction.needsReview { project.pages[i].reviewReasons.append("paragraph") }
                } else if reconstructionError != nil {
                    if !project.pages[i].reviewReasons.contains("paragraph") { project.pages[i].reviewReasons.append("paragraph") }
                }
                project.pages[i].rawResponse = response.rawResponse
                if let result = project.pages[i].result, (!result.runningHeaders.isEmpty || result.pageNumber != nil), project.pages[i].layoutRegions.contains(where: { $0.kind == "topCandidate" }) {
                    let input = project.pages[i], worker = recognizeFurniture
                    do {
                        let regions = try await Task.detached(priority: .utility) { try worker(input) }.value
                        guard !Task.isCancelled, let current = project.pages.firstIndex(where: { $0.id == id }) else { break }
                        project.pages[current].layoutRegions = regions
                        project.pages[current].reviewReasons.removeAll { $0 == "furnitureAnalysis" }
                    } catch {
                        if !project.pages[i].reviewReasons.contains("furnitureAnalysis") { project.pages[i].reviewReasons.append("furnitureAnalysis") }
                    }
                }
                guard !Task.isCancelled, let i = project.pages.firstIndex(where: { $0.id == id }) else { break }
                if response.needsReview { project.pages[i].reviewReasons.append(response.result == nil ? "response" : "model") }; project.pages[i].needsReview = project.pages[i].needsReview || response.needsReview; project.pages[i].status = .completed; project.pages[i].errorMessage = nil
                let duration = Date().timeIntervalSince(start); elapsedPerPage = elapsedPerPage.map { ($0 + duration) / 2 } ?? duration
            } catch {
                guard let i = project.pages.firstIndex(where: { $0.id == id }) else { continue }
                if Task.isCancelled { project.pages[i].status = .pending; break }
                if error is LocalInferenceError { project.pages[i].status = .pending; connection = "エラー"; self.error = error.localizedDescription; saveNow(); break }
                if case LMStudioError.disconnected = error { project.pages[i].status = .pending; connection = "未接続"; self.error = "推論サーバーとの接続が切れました。設定と状態を確認して再開してください。"; saveNow(); break }
                if case LMStudioError.server = error { project.pages[i].status = .pending; self.error = error.localizedDescription; saveNow(); break }
                if case LMStudioError.modelMissing = error { project.pages[i].status = .pending; self.error = error.localizedDescription; saveNow(); break }
                project.pages[i].status = .failed; project.pages[i].errorMessage = error.localizedDescription
            }
            PageReview.assess(&project.pages)
            if !saveNow() { break }
        }
    }
    /// Reprocess only unedited, unconfirmed results. Snapshot checks prevent delayed writes over edits.
    func reconstructExisting(selectedOnly: Bool) {
        guard !isBusy else { return }
        let ids = project.pages.filter { $0.illustrations.isEmpty && $0.result != nil && ($0.pageTypeOverride ?? $0.suggestedPageType ?? $0.result?.pageType) == .body && !$0.isProofread && !$0.reviewConfirmed && $0.status != .excluded && (!selectedOnly || $0.id == selectedID) }.map(\.id)
        guard !ids.isEmpty else { error = "対象となる未校正・未確認のOCR結果がありません。"; return }
        let projectID = project.id
        let worker = reconstruct
        isReconstructing = true
        Task {
            defer { isReconstructing = false; reconstructionProgress = "" }
            var failures = 0
            for (position, id) in ids.enumerated() {
                guard project.id == projectID, let i = project.pages.firstIndex(where: { $0.id == id }) else { break }
                let snapshot = project.pages[i]
                reconstructionProgress = "段落復元 \(position + 1) / \(ids.count)"
                do {
                    var input = snapshot; input.result?.pageType = .body
                    let candidate = input
                    let output = try await Task.detached(priority: .utility) { try worker(candidate) }.value
                    guard project.id == projectID, let current = project.pages.firstIndex(where: { $0.id == id }), project.pages[current] == snapshot else { continue }
                    var restored = output.result; restored.pageType = snapshot.result?.pageType ?? .unknown
                    project.pages[current].result = restored
                    // A repeat may be idempotent even though its previous correction still needs review.
                    if output.needsReview && !project.pages[current].reviewReasons.contains("paragraph") {
                        project.pages[current].reviewReasons.append("paragraph")
                    }
                } catch {
                    guard project.id == projectID, let current = project.pages.firstIndex(where: { $0.id == id }), project.pages[current] == snapshot else { continue }
                    if !project.pages[current].reviewReasons.contains("paragraph") { project.pages[current].reviewReasons.append("paragraph") }
                    failures += 1
                }
                PageReview.assess(&project.pages)
                if store != nil && !saveNow() { return }
            }
            if failures > 0 { error = "\(failures)ページの画像を解析できませんでした。元のOCR結果を保持し、要確認にしました。" }
            scheduleSave()
        }
    }
    /// Reassess old projects without changing source images or manual classifications.
    func reassessExisting(selectedOnly: Bool) {
        guard !isBusy else { return }
        var indices: [URL: Int] = [:]
        for page in project.pages where indices[page.sourceURL] == nil { indices[page.sourceURL] = indices.count }
        let ids = project.pages.filter { !$0.isProofread && !$0.reviewConfirmed && $0.status != .excluded && (!selectedOnly || $0.id == selectedID) }.map(\.id)
        guard !ids.isEmpty else { error = "対象となる未校正・未確認のページがありません。"; return }
        let projectID = project.id, worker = recognizeFurniture
        isReconstructing = true
        Task {
            defer { isReconstructing = false; reconstructionProgress = "" }
            var failures = 0
            for (position, id) in ids.enumerated() {
                guard project.id == projectID, let i = project.pages.firstIndex(where: { $0.id == id }) else { break }
                let snapshot = project.pages[i], sourceIndex = indices[snapshot.sourceURL] ?? 12
                reconstructionProgress = "画像と柱の再判定 \(position + 1) / \(ids.count)"
                do {
                    let analysis = try await Task.detached(priority: .utility) { () throws -> (PageType?, [LayoutRegion]) in
                        guard FileManager.default.fileExists(atPath: snapshot.sourceURL.path) else { throw CocoaError(.fileNoSuchFile) }
                        let suggestion = PageTypeClassifier.suggest(url: snapshot.sourceURL, sourceIndex: sourceIndex)
                        var input = snapshot; input.suggestedPageType = suggestion
                        input.layoutRegions = try ImageProcessor().refreshLayoutRegions(page: snapshot)
                        return (suggestion, try worker(input))
                    }.value
                    guard project.id == projectID, let current = project.pages.firstIndex(where: { $0.id == id }), project.pages[current] == snapshot else { continue }
                    project.pages[current].suggestedPageType = analysis.0
                    project.pages[current].layoutRegions = analysis.1
                    project.pages[current].reviewReasons.removeAll { $0 == "pageType" || $0 == "furnitureAnalysis" }
                    if snapshot.pageTypeOverride == nil && (analysis.0 == .cover || analysis.0 == .frontispiece) { project.pages[current].reviewReasons.append("pageType") }
                    if snapshot.result == nil { project.pages[current].needsReview = !project.pages[current].reviewReasons.isEmpty }
                } catch {
                    guard project.id == projectID, let current = project.pages.firstIndex(where: { $0.id == id }), project.pages[current] == snapshot else { continue }
                    if !project.pages[current].reviewReasons.contains("furnitureAnalysis") { project.pages[current].reviewReasons.append("furnitureAnalysis") }
                    project.pages[current].needsReview = true
                    failures += 1
                }
                PageReview.assess(&project.pages)
                if store != nil && !saveNow() { return }
            }
            if failures > 0 { error = "\(failures)ページの画像を解析できませんでした。既存の内容を保持し、要確認にしました。" }
            scheduleSave()
        }
    }
    func reassessPageEvidence() {
        guard !isBusy else { return }
        PageReview.assess(&project.pages)
        scheduleSave()
    }
    func retrySelected() { guard let i = selectedIndex else { return }; project.pages[i].status = .pending; project.pages[i].reviewConfirmed = false; scheduleSave() }
    func retryErrors() { for i in project.pages.indices where project.pages[i].status == .failed { project.pages[i].status = .pending }; scheduleSave() }
    func moveSelected(_ delta: Int) {
        guard let i = selectedIndex else { return }; let destination = i + delta
        guard project.pages.indices.contains(destination) else { return }
        project.pages.swapAt(i, destination)
        for n in project.pages.indices { project.pages[n].order = n }; PageReview.assess(&project.pages); scheduleSave()
    }
    func toggleSelectedExclusion() {
        guard !isBusy, let i = selectedIndex else { return }
        project.pages[i].status = project.pages[i].status == .excluded ? (project.pages[i].result == nil ? .pending : .completed) : .excluded
        PageReview.assess(&project.pages)
        scheduleSave()
    }
    func setPageType(_ type: PageType?) {
        guard !isBusy, let i = selectedIndex else { return }
        if type == .illustration { addIllustration() }
        project.pages[i].pageTypeOverride = type
        project.pages[i].reviewConfirmed = false
        project.pages[i].reviewReasons.removeAll { $0 == "pageType" }
        let effective = type ?? project.pages[i].suggestedPageType ?? project.pages[i].result?.pageType
        if type == nil && (effective == .cover || effective == .frontispiece) { project.pages[i].reviewReasons.append("pageType") }
        project.pages[i].needsReview = !project.pages[i].reviewReasons.isEmpty
        if project.pages[i].result != nil { PageReview.assess(&project.pages) }
        scheduleSave()
    }
    func addIllustration() {
        guard !isBusy, let i = selectedIndex else { return }
        let page = project.pages[i]
        var state = page.illustrationState ?? IllustrationState()
        state.isManual = true
        let item = Illustration.make(page: page)
        if !state.items.contains(where: { $0.rect == item.rect && $0.sourceCrop == item.sourceCrop && $0.rotation == item.rotation && $0.deskewAngle == item.deskewAngle }) {
            state.items.append(item)
        }
        project.pages[i].illustrationState = state
        illustrationChanged(at: i)
    }
    func updateIllustration(_ item: Illustration) {
        guard !isBusy, Illustration.valid(item.rect), item.beforeBlock >= 0,
              let i = selectedIndex, let j = project.pages[i].illustrationState?.items.firstIndex(where: { $0.id == item.id }) else { return }
        guard project.pages[i].illustrationState?.items[j] != item else { return }
        project.pages[i].illustrationState?.items[j] = item
        project.pages[i].illustrationState?.isManual = true
        illustrationChanged(at: i)
    }
    func removeIllustration(_ id: UUID) {
        guard !isBusy, let i = selectedIndex else { return }
        project.pages[i].illustrationState?.items.removeAll { $0.id == id }
        project.pages[i].illustrationState?.isManual = true
        illustrationChanged(at: i)
    }
    func moveIllustration(_ id: UUID, by offset: Int) {
        guard !isBusy, let i = selectedIndex, let j = project.pages[i].illustrationState?.items.firstIndex(where: { $0.id == id }),
              let count = project.pages[i].illustrationState?.items.count, (0..<count).contains(j + offset) else { return }
        project.pages[i].illustrationState?.items.swapAt(j, j + offset)
        project.pages[i].illustrationState?.isManual = true
        illustrationChanged(at: i)
    }
    private func illustrationChanged(at index: Int) {
        project.pages[index].reviewConfirmed = false
        project.pages[index].reviewReasons.removeAll { $0 == "illustration" }
        project.pages[index].needsReview = !project.pages[index].reviewReasons.isEmpty
        scheduleSave()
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
        project.pages[i].reviewConfirmed = false
        project.pages[i].reviewReasons.removeAll { $0 == "furniture" || $0 == "manualFurniture" }
        if !project.pages[i].heldTexts.isEmpty { project.pages[i].reviewReasons.append("furniture") }
        project.pages[i].needsReview = !project.pages[i].reviewReasons.isEmpty
        PageReview.assess(&project.pages)
        scheduleSave()
    }
    func splitSelected() {
        guard !isBusy, let i = selectedIndex, project.pages[i].side == .single, project.pages[i].result == nil, project.pages[i].illustrations.isEmpty else { return }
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
        guard let other, project.pages[i].result == nil, project.pages[other].result == nil, project.pages[i].illustrations.isEmpty, project.pages[other].illustrations.isEmpty else { return }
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
            if FileManager.default.fileExists(atPath: url.path) {
                if project.pages[i].sourceURL.standardizedFileURL != url.standardizedFileURL && !project.pages[i].reviewReasons.contains("furnitureAnalysis") { project.pages[i].reviewReasons.append("furnitureAnalysis") }
                project.pages[i].sourceURL = url; project.pages[i].bookmark = try? SourceBookmark.make(for: url)
            }
        }
        PageReview.assess(&project.pages)
        scheduleSave()
    }
}
