import AppKit
import Combine
import Foundation

@MainActor
final class RuntimeUpdateViewModel: ObservableObject {
    @Published private(set) var cache = ReleaseCheckCache()
    @Published private(set) var isChecking = false
    @Published private(set) var checkError: String?
    @Published private(set) var confirmedThisSession = false
    @Published private(set) var currentRuntime = try? RuntimeDescriptor.load()
    @Published private(set) var installed: [RuntimeCatalogEntry] = []
    @Published var chosenRuntimeID = "__bundled__" {
        didSet { if chosenRuntimeID != oldValue { invalidateValidation() } }
    }
    @Published private(set) var hasPrevious = false
    @Published private(set) var validationStatus = RuntimeValidationStatus.unverified
    @Published private(set) var isInspectingValidation = false
    @Published private(set) var validationDetails: String?
    @Published private(set) var operationMessage: String?
    @Published private(set) var regressionProgress = ""
    private var inspectionGeneration = UUID()
    private let service: GitHubReleaseService
    private let manager: RuntimeManager
    init(service: GitHubReleaseService = GitHubReleaseService(), manager: RuntimeManager = .shared) { self.service = service; self.manager = manager }
    var chosenRuntime: RuntimeDescriptor? {
        if chosenRuntimeID == "__bundled__" { return try? RuntimeDescriptor.load() }
        return installed.first(where: { $0.id == chosenRuntimeID })?.descriptor
    }
    var canActivate: Bool { chosenRuntimeID == "__bundled__" || validationStatus == .passed }
    func invalidateValidation() { inspectionGeneration = UUID(); validationStatus = .unverified; validationDetails = nil }
    func inspectValidation(config: LocalModelConfiguration, settings: OCRSettings) async {
        guard !isInspectingValidation else { return }
        isInspectingValidation = true
        let generation = inspectionGeneration
        defer { isInspectingValidation = false }
        do {
            guard let runtime = chosenRuntime, runtime.manifest != nil else { throw LocalInferenceError.startup("検証状態の照合にはマニフェストが必要です。") }
            let (status, environment) = try await manager.inspection(runtime: runtime, config: config, settings: settings)
            guard generation == inspectionGeneration else { return }
            validationStatus = status
            validationDetails = "\(environment.chip) / \(environment.architecture) / \(environment.osVersion)"
        } catch {
            guard generation == inspectionGeneration else { return }
            validationStatus = .unverified; validationDetails = error.localizedDescription
        }
    }
    func restoreCache() async {
        if !isChecking { cache = await service.cached() }
        await refreshInventory()
        if let selection = try? await manager.selection() { chosenRuntimeID = selection.currentID ?? "__bundled__" }
    }
    private func refreshInventory() async {
        do {
            currentRuntime = try await manager.current()
            installed = try await manager.entries()
            hasPrevious = try await manager.selection().previousID != nil
        } catch { currentRuntime = nil; operationMessage = error.localizedDescription; installed = (try? await manager.entries()) ?? [] }
    }
    func check() async {
        guard !isChecking else { return }
        isChecking = true; checkError = nil; confirmedThisSession = false
        defer { isChecking = false }
        do { cache = try await service.check(); confirmedThisSession = true }
        catch { cache = await service.cached(); checkError = error.localizedDescription }
    }
    private func perform(project: ProjectViewModel, operation: @escaping @MainActor () async throws -> Void) {
        guard !project.isBusy, !isInspectingValidation else { return }
        project.isManagingRuntime = true; operationMessage = nil
        project.runtimeOperationTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "推論ランタイムの検証・切り替え")
            defer { ProcessInfo.processInfo.endActivity(activity); project.isManagingRuntime = false; project.runtimeOperationTask = nil }
            do { try await operation() }
            catch { operationMessage = Task.isCancelled ? "処理をキャンセルしました。" : error.localizedDescription }
            await refreshInventory()
        }
    }
    func register(project: ProjectViewModel) {
        guard !project.isBusy else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "runtime-manifest.jsonを含むランタイムフォルダを選択してください。"
        guard panel.runModal() == .OK, let source = panel.url else { return }
        perform(project: project) {
            let runtime = try await self.manager.register(source: source)
            self.chosenRuntimeID = runtime.manifest!.id; self.invalidateValidation()
            self.operationMessage = "登録しました。使用する前に回帰テストを実行してください。"
        }
    }
    func validate(project: ProjectViewModel) {
        let id = chosenRuntimeID
        let config = project.localModels; let settings = project.project.settings
        config.save()
        perform(project: project) {
            let monitor = Task {
                while !Task.isCancelled {
                    self.regressionProgress = await self.manager.progress()
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { break }
                }
            }
            defer { monitor.cancel(); self.regressionProgress = "" }
            self.validationStatus = .running
            do {
                let result = try await self.manager.validate(id: id, config: config, settings: settings)
                self.validationStatus = result.status
                self.operationMessage = "検証結果: \(result.status.rawValue)\n\(result.failures.joined(separator: "\n"))\n報告: \(result.reportDirectory ?? "")"
            } catch { self.validationStatus = .failed; throw error }
        }
    }
    func activate(project: ProjectViewModel, rollback: Bool = false, bundled: Bool = false) {
        let selected = chosenRuntimeID
        let config = project.localModels; let settings = project.project.settings
        config.save()
        perform(project: project) {
            let id = bundled ? "__bundled__" : (rollback ? try await self.manager.selection().previousID : selected)
            guard let id else { throw LocalInferenceError.startup("以前の使用版の記録がありません。") }
            try await self.manager.select(id: id, config: config, settings: settings)
            self.chosenRuntimeID = id
            if let runtime = try? await self.manager.current(),
               let (status, environment) = try? await self.manager.inspection(runtime: runtime, config: config, settings: settings) {
                self.validationStatus = status
                self.validationDetails = "\(environment.chip) / \(environment.architecture) / \(environment.osVersion)"
            }
            self.operationMessage = "使用版を切り替えました。モデルは使用可能です。"
        }
    }
}
