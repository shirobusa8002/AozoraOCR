import Darwin
import Foundation

actor RuntimeManager {
    static let shared: RuntimeManager = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing-runtime-isolated") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("AozoraOCR-UI-\(getpid())")
            return RuntimeManager(catalog: RuntimeCatalog(directory: root.appendingPathComponent("Runtimes")),
                                  records: RuntimeValidationStore(directory: root.appendingPathComponent("Records")))
        }
        #endif
        return RuntimeManager()
    }()
    private let catalog: RuntimeCatalog
    private let records: RuntimeValidationStore
    private let engine: LocalInferenceEngine
    private let runner: RuntimeRegressionRunner
    private let corpusDirectory: URL
    private var busy = false
    private var contexts: [String: RuntimeValidationContext] = [:]
    init(catalog: RuntimeCatalog = RuntimeCatalog(), records: RuntimeValidationStore = RuntimeValidationStore(), engine: LocalInferenceEngine = .shared,
         runner: RuntimeRegressionRunner = RuntimeRegressionRunner(), corpusDirectory: URL = RuntimeRegressionCorpus.bundledDirectory) {
        self.catalog = catalog; self.records = records; self.engine = engine; self.runner = runner; self.corpusDirectory = corpusDirectory
    }
    private func begin() throws {
        guard !busy else { throw LocalInferenceError.startup("OCR・モデル読み込み・ランタイム操作の終了を待ってください。") }
        busy = true
    }
    func current() throws -> RuntimeDescriptor { try catalog.current() }
    func entries() throws -> [RuntimeCatalogEntry] { try catalog.entries() }
    func selection() throws -> RuntimeSelection { try catalog.selection() }
    func progress() async -> String { await runner.progress }
    func register(source: URL) async throws -> RuntimeDescriptor {
        try begin(); defer { busy = false }
        return try await catalog.register(source: source)
    }
    private func context(for descriptor: RuntimeDescriptor, config: LocalModelConfiguration, settings: OCRSettings) async throws -> RuntimeValidationContext {
        guard let manifest = descriptor.manifest else { throw LocalInferenceError.startup("検証情報がないランタイムです。同梱版へ復旧してください。") }
        try manifest.verifyFiles(in: descriptor.directory)
        let urls = try config.resolve()
        func identity(_ url: URL) throws -> String {
            var info = stat()
            guard stat(url.path, &info) == 0 else { throw LocalInferenceError.models("モデルが見つかりません: \(url.lastPathComponent)") }
            return "\(url.path)|\(info.st_ino)|\(info.st_size)|\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
        }
        let corpus = try RuntimeRegressionCorpus.load(directory: corpusDirectory)
        let key = try RuntimeValidationContext.fingerprint([RuntimeValidationContext.fingerprint(manifest), identity(urls.model), identity(urls.projector),
                                                           RuntimeValidationContext.fingerprint(settings), RuntimeValidationContext.fingerprint(RuntimeEnvironment.current), corpus.fingerprint])
        if let context = contexts[key] { return context }
        let context = try await Task.detached {
            try RuntimeValidationContext.make(manifest: manifest, model: urls.model, projector: urls.projector, settings: settings, fixturesFingerprint: corpus.fingerprint)
        }.value
        contexts = [key: context]
        return context
    }
    func inspection(runtime: RuntimeDescriptor, config: LocalModelConfiguration, settings: OCRSettings) async throws -> (RuntimeValidationStatus, RuntimeEnvironment) {
        let context = try await context(for: runtime, config: config, settings: settings)
        return (records.status(for: runtime.manifest!.id, context: context), context.environment)
    }
    private func prepare(_ descriptor: RuntimeDescriptor, config: LocalModelConfiguration, settings: OCRSettings) async throws {
        if let manifest = descriptor.manifest { try manifest.verifyFiles(in: descriptor.directory) }
        else if descriptor.origin != .bundled { throw LocalInferenceError.startup("追加ランタイムのマニフェストがありません。") }
        if descriptor.origin == .installed {
            let context = try await context(for: descriptor, config: config, settings: settings)
            guard records.status(for: descriptor.manifest!.id, context: context) == .passed else {
                throw LocalInferenceError.startup("このモデル・設定・環境で未検証または不合格です。回帰テストを実行するか、同梱版へ復旧してください。")
            }
        }
        await engine.useRuntimeDirectory(descriptor.directory)
    }
    func load(config: LocalModelConfiguration, settings: OCRSettings) async throws {
        try begin(); defer { busy = false }
        do { try await prepare(catalog.current(), config: config, settings: settings); _ = try await engine.ensureReady(configuration: config) }
        catch { throw Self.displayable(error) }
    }
    func recognize(page: OCRPage, settings: OCRSettings, config: LocalModelConfiguration) async throws -> OCRResponse {
        try begin(); defer { busy = false }
        do {
            try await prepare(catalog.current(), config: config, settings: settings)
            let connection = try await engine.ensureReady(configuration: config)
            var local = settings; local.endpoint = connection.endpoint; local.model = InferenceConnection.modelAlias
            return try await OCRClient(bearerToken: connection.token).recognize(page: page, settings: local)
        } catch {
            if Task.isCancelled { await engine.stop(); throw CancellationError() }
            throw Self.displayable(error)
        }
    }
    func validate(id: String?, config: LocalModelConfiguration, settings: OCRSettings) async throws -> RuntimeValidationRecord {
        try begin(); defer { busy = false }
        await engine.stop()
        return try await runner.run(baseline: catalog.current(), candidate: catalog.descriptor(id: id), config: config, settings: settings,
                                    corpus: RuntimeRegressionCorpus.load(directory: corpusDirectory), store: records)
    }
    func select(id: String?, config: LocalModelConfiguration, settings: OCRSettings) async throws {
        try begin(); defer { busy = false }
        let old = (try? catalog.selection()) ?? RuntimeSelection()
        let target = id == "__bundled__" ? nil : id
        let descriptor = try catalog.descriptor(id: target)
        do {
            try await prepare(descriptor, config: config, settings: settings)
            _ = try await engine.ensureReady(configuration: config)
            try Task.checkCancellation()
            let previous = old.currentID == target ? old.previousID : (old.currentID ?? "__bundled__")
            try catalog.saveSelection(RuntimeSelection(currentID: target, previousID: previous))
        } catch {
            await engine.stop()
            if let previous = try? catalog.descriptor(id: old.currentID) { await engine.useRuntimeDirectory(previous.directory) }
            throw Self.displayable(error)
        }
    }
    private static func displayable(_ error: any Error) -> any Error {
        if error is LocalInferenceError || error is OCRClientError || error is CancellationError { return error }
        return LocalInferenceError.startup("選択したランタイムを利用できません。同梱版への復旧を選択できます。\n\(error.localizedDescription)")
    }
}
