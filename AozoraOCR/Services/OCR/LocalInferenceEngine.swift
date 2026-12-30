import Darwin
import Foundation

enum LocalInferenceError: LocalizedError {
    case models(String), runtimeMissing, startup(String), timedOut
    var errorDescription: String? {
        switch self {
        case .models(let message): message
        case .runtimeMissing: "同梱推論エンジンが見つかりません。推論ランタイムを含めてアプリをビルドしてください。"
        case .startup(let message): "内蔵推論を起動できません。モデルの対応・メモリ空き容量を確認してください。\n\(message)"
        case .timedOut: "モデルの読み込みが300秒以内に完了しませんでした。モデルと空きメモリを確認してください。"
        }
    }
}

enum InferenceEngineState: String, Sendable {
    case stopped = "停止中", starting = "モデル読み込み中", ready = "使用可能", stopping = "停止処理中", failed = "エラー"
}
struct InferenceConnection: Sendable {
    let endpoint: String
    let token: String
    static let modelAlias = "aozora-muse-glimmer"
}

/// Serializes log writes from both output pipes and retains only the latest 1 MiB.
private final class InferenceLog: @unchecked Sendable {
    private let lock = NSLock()
    private var tail = Data()
    private let url: URL?
    init(url: URL?) { self.url = url }
    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        tail.append(data)
        if tail.count > 1_048_576 { tail = Data(tail.suffix(1_048_576)) }
        if let url { try? tail.write(to: url, options: .atomic) }
    }
    var detail: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: tail.suffix(3000), as: UTF8.self)
    }
}

private final class InferenceProcess: @unchecked Sendable {
    let process = Process()
    let lifetime = Pipe()
    let output = Pipe()
    let errors = Pipe()
    let log: InferenceLog
    let accessURLs: [URL]
    private let finishLock = NSLock()
    private var finished = false
    init(supervisor: URL, server: URL, arguments: [String], token: String, urls: [URL], logURL: URL?) throws {
        accessURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
        log = InferenceLog(url: logURL)
        process.executableURL = supervisor
        process.arguments = [server.path] + arguments
        // Do not inherit LLAMA_ARG_* or library overrides from the launching shell.
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "LLAMA_API_KEY": token]
        process.standardInput = lifetime
        process.standardOutput = output
        process.standardError = errors
        let logger = log
        for pipe in [output, errors] {
            let descriptor = pipe.fileHandleForReading.fileDescriptor
            pipe.fileHandleForReading.readabilityHandler = { handle in
                var buffer = [UInt8](repeating: 0, count: 16_384)
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count > 0 { logger.append(Data(buffer.prefix(count))) }
                else if count == 0 { handle.readabilityHandler = nil }
            }
        }
        do { try process.run() }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            accessURLs.forEach { $0.stopAccessingSecurityScopedResource() }
            throw error
        }
        // The supervisor must see EOF as soon as the app's write end is closed.
        try? lifetime.fileHandleForReading.close()
    }
    func requestStop() { try? lifetime.fileHandleForWriting.close() }
    func waitForExit() async {
        await Task.detached {
            // Foundation's waitUntilExit can miss a run-loop notification for a fast exit.
            while self.process.isRunning { try? await Task.sleep(for: .milliseconds(25)) }
            self.finish()
        }.value
    }
    private func finish() {
        finishLock.lock(); defer { finishLock.unlock() }
        guard !finished else { return }; finished = true
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        try? output.fileHandleForReading.close()
        try? errors.fileHandleForReading.close()
        accessURLs.forEach { $0.stopAccessingSecurityScopedResource() }
    }
}

actor LocalInferenceEngine {
    static let shared = LocalInferenceEngine()
    private(set) var state: InferenceEngineState = .stopped
    private var startup: Task<InferenceConnection, Error>?
    private var shutdown: Task<Void, Never>?
    private var runtime: InferenceProcess?
    private var connection: InferenceConnection?
    private var configuration: LocalModelConfiguration?
    private var generation = UUID()
    private var directory: URL?
    private let persistDiagnostics: Bool
    private let startupTimeout: Duration
    private let probe: (@Sendable (URLRequest) async throws -> Data)?

    init(runtimeDirectory: URL? = nil, startupTimeout: Duration = .seconds(300), persistDiagnostics: Bool = true, probe: (@Sendable (URLRequest) async throws -> Data)? = nil) {
        directory = runtimeDirectory ?? Bundle.main.resourceURL?.appendingPathComponent("Inference")
        self.persistDiagnostics = persistDiagnostics
        self.startupTimeout = startupTimeout
        self.probe = probe
    }
    func useRuntimeDirectory(_ directory: URL) async {
        guard self.directory != directory else { return }
        await stop()
        self.directory = directory
    }
    func currentState() -> InferenceEngineState {
        if state == .ready, runtime?.process.isRunning != true { state = .failed }
        return state
    }
    func ensureReady(configuration config: LocalModelConfiguration) async throws -> InferenceConnection {
        try Task.checkCancellation()
        if let shutdown { await shutdown.value; try Task.checkCancellation() }
        if configuration == config, runtime?.process.isRunning == true, let connection { return connection }
        if configuration != nil && configuration != config { await stop() }
        if let startup { return try await awaitStartup(startup) }
        if runtime != nil { await stop() }
        configuration = config
        let id = UUID(); generation = id; state = .starting
        let task = Task { try await self.launch(config: config, id: id) }
        startup = task
        return try await awaitStartup(task)
    }
    private func awaitStartup(_ task: Task<InferenceConnection, Error>) async throws -> InferenceConnection {
        try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: { Task { await self.stop() } }
    }
    func stop() async { await stop(finalState: .stopped) }
    private func stop(finalState: InferenceEngineState) async {
        if let shutdown { await shutdown.value; return }
        let id = UUID(); generation = id
        startup?.cancel(); startup = nil
        let previous = runtime; runtime = nil; connection = nil; configuration = nil
        state = .stopping
        previous?.requestStop()
        let task = Task {
            if let previous { await previous.waitForExit() }
            if self.generation == id { self.state = finalState }
            self.shutdown = nil
        }
        shutdown = task
        await task.value
    }
    /// A nil port is used by the standalone comparison worker, which has no listener.
    static func launchArguments(model: URL, projector: URL, manifest: RuntimeManifest?, port: UInt16?) throws -> [String] {
        var arguments = ["--model", model.path, "--mmproj", projector.path]
        if let port { arguments += ["--host", "127.0.0.1", "--port", String(port)] }
        arguments += ["--alias", InferenceConnection.modelAlias,
                      "--ctx-size", "8192", "--parallel", "1", "--batch-size", "512", "--ubatch-size", "128",
                      "--jinja", "--reasoning-effort", "low", "--no-webui"]
        #if arch(arm64)
        arguments += ["--n-gpu-layers", "99"]
        #else
        arguments += ["--n-gpu-layers", "0", "--no-mmproj-offload"]
        #endif
        if manifest?.supportedOptions?.contains("--prompt-hints") ?? (manifest == nil || manifest?.commit == RuntimeManifest.bundledCommit) {
            arguments += ["--prompt-hints", "off"]
        }
        if let supported = manifest?.supportedOptions {
            let missing = arguments.filter { $0.hasPrefix("--") && !supported.contains($0) }
            guard missing.isEmpty else { throw LocalInferenceError.startup("この版が対応していない起動設定: \(missing.joined(separator: ", "))") }
        }
        return arguments
    }

    private func launch(config: LocalModelConfiguration, id: UUID) async throws -> InferenceConnection {
        do {
            let urls = try config.resolve()
            let access = [urls.model, urls.projector].filter { $0.startAccessingSecurityScopedResource() }
            defer { access.forEach { $0.stopAccessingSecurityScopedResource() } }
            try LocalModelConfiguration.validateGGUF(urls.model)
            try LocalModelConfiguration.validateGGUF(urls.projector)
            guard urls.model != urls.projector else { throw LocalInferenceError.models("モデル本体とプロジェクターには別のファイルを指定してください。") }
            guard let directory else { throw LocalInferenceError.runtimeMissing }
            let server = directory.appendingPathComponent("llama-server")
            let supervisor = directory.appendingPathComponent("inference-supervisor")
            guard FileManager.default.isExecutableFile(atPath: server.path), FileManager.default.isExecutableFile(atPath: supervisor.path) else { throw LocalInferenceError.runtimeMissing }
            let logDirectory = persistDiagnostics && probe == nil ? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Logs/AozoraOCR") : nil
            if let logDirectory { try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true) }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: startupTimeout)
            for attempt in 0..<3 {
                try Task.checkCancellation()
                guard generation == id else { throw CancellationError() }
                let port = try Self.availablePort()
                let token = UUID().uuidString + UUID().uuidString
                let result = InferenceConnection(endpoint: "http://127.0.0.1:\(port)", token: token)
                let arguments = try Self.launchArguments(model: urls.model, projector: urls.projector,
                                                         manifest: try? RuntimeManifest.load(from: directory), port: port)
                let process = try InferenceProcess(supervisor: supervisor, server: server, arguments: arguments, token: token,
                                                   urls: [urls.model, urls.projector], logURL: logDirectory?.appendingPathComponent("inference.log"))
                runtime = process
                var lastProbeError = ""
                while clock.now < deadline {
                    try Task.checkCancellation()
                    guard generation == id else { throw CancellationError() }
                    guard process.process.isRunning else { break }
                    do {
                        var request = URLRequest(url: URL(string: result.endpoint + "/health")!)
                        request.timeoutInterval = 2
                        _ = try await probeRequest(request)
                        var settings = OCRSettings(); settings.endpoint = result.endpoint; settings.model = InferenceConnection.modelAlias
                        let client = OCRClient(transport: probe, bearerToken: token)
                        guard try await client.checkConnection(settings: settings).contains(InferenceConnection.modelAlias) else { throw OCRClientError.modelMissing }
                        try Task.checkCancellation()
                        guard generation == id, process.process.isRunning else { throw CancellationError() }
                        connection = result; startup = nil; state = .ready
                        return result
                    } catch is CancellationError { throw CancellationError() }
                    catch { lastProbeError = error.localizedDescription }
                    try await Task.sleep(for: .milliseconds(200))
                }
                let detail = process.log.detail
                process.requestStop()
                await process.waitForExit()
                if generation == id { runtime = nil }
                if clock.now >= deadline { throw LocalInferenceError.timedOut }
                let portConflict = detail.localizedCaseInsensitiveContains("address already in use") || detail.localizedCaseInsensitiveContains("failed to bind")
                if !portConflict || attempt == 2 { throw LocalInferenceError.startup(detail.isEmpty ? lastProbeError : detail) }
            }
            throw LocalInferenceError.startup("空きポートを確保できませんでした。")
        } catch {
            if generation == id { await stop(finalState: error is CancellationError ? .stopped : .failed) }
            throw error
        }
    }
    func interruptForValidation() async throws -> Bool {
        guard state == .ready, let runtime else { throw LocalInferenceError.startup("検証用の推論プロセスがありません。") }
        runtime.process.interrupt()
        await runtime.waitForExit()
        return currentState() == .failed
    }
    func validationMemorySample() async -> UInt64 {
        await RuntimeProcessTools.memoryBytes(supervisorPID: runtime?.process.processIdentifier)
    }
    private func probeRequest(_ request: URLRequest) async throws -> Data {
        if let probe { return try await probe(request) }
        let (data, response) = try await OCRClient.defaultSession.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw OCRClientError.server("読み込み中") }
        return data
    }
    private static func availablePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw LocalInferenceError.startup("ソケットを作成できません。") }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard bound == 0, named == 0 else { throw LocalInferenceError.startup("空きポートを取得できません。") }
        return UInt16(bigEndian: address.sin_port)
    }
}

struct OCRService: Sendable {
    var engine: LocalInferenceEngine? = nil
    func recognize(page: OCRPage, settings: OCRSettings) async throws -> OCRResponse {
        if settings.backend == .external { return try await OCRClient().recognize(page: page, settings: settings) }
        guard let engine else {
            let config = LocalModelConfiguration.load()
            if !config.modelPath.isEmpty, !config.projectorPath.isEmpty { config.save() }
            return try await RuntimeManager.shared.recognize(page: page, settings: settings, config: config)
        }
        do {
            let connection = try await engine.ensureReady(configuration: LocalModelConfiguration.load())
            var local = settings; local.endpoint = connection.endpoint; local.model = InferenceConnection.modelAlias
            return try await OCRClient(bearerToken: connection.token).recognize(page: page, settings: local)
        } catch {
            if Task.isCancelled { await engine.stop(); throw CancellationError() }
            throw error
        }
    }
}
