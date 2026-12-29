import Foundation

struct RuntimeRegressionWorker: Sendable {
    let load: @Sendable () async throws -> Void
    let recognize: @Sendable (OCRPage, OCRSettings) async throws -> OCRResponse
    let stop: @Sendable () async -> Void
    let interrupt: @Sendable () async throws -> Bool
    let memory: @Sendable () async -> UInt64
    init(load: @escaping @Sendable () async throws -> Void, recognize: @escaping @Sendable (OCRPage, OCRSettings) async throws -> OCRResponse,
         stop: @escaping @Sendable () async -> Void, interrupt: @escaping @Sendable () async throws -> Bool, memory: @escaping @Sendable () async -> UInt64) {
        self.load = load; self.recognize = recognize; self.stop = stop; self.interrupt = interrupt; self.memory = memory
    }
    init(directory: URL, config: LocalModelConfiguration) {
        let engine = LocalInferenceEngine(runtimeDirectory: directory)
        load = { _ = try await engine.ensureReady(configuration: config) }
        recognize = { page, settings in
            do {
                let connection = try await engine.ensureReady(configuration: config)
                var local = settings; local.endpoint = connection.endpoint; local.model = InferenceConnection.modelAlias
                return try await OCRClient(bearerToken: connection.token).recognize(page: page, settings: local)
            } catch {
                if Task.isCancelled { await engine.stop(); throw CancellationError() }
                throw error
            }
        }
        stop = { await engine.stop() }
        interrupt = { try await engine.interruptForValidation() }
        memory = { await engine.validationMemorySample() }
    }
}

actor RuntimeRegressionRunner {
    private(set) var progress = ""
    private(set) var isRunning = false
    private let worker: @Sendable (URL, LocalModelConfiguration) -> RuntimeRegressionWorker
    init(worker: @escaping @Sendable (URL, LocalModelConfiguration) -> RuntimeRegressionWorker = { RuntimeRegressionWorker(directory: $0, config: $1) }) { self.worker = worker }

    func run(baseline: RuntimeDescriptor, candidate: RuntimeDescriptor, config: LocalModelConfiguration, settings: OCRSettings,
             corpus: RuntimeRegressionCorpus, store: RuntimeValidationStore = RuntimeValidationStore()) async throws -> RuntimeValidationRecord {
        guard !isRunning else { throw LocalInferenceError.startup("回帰テストは既に実行中です。") }
        isRunning = true; defer { isRunning = false; progress = "" }
        let root = store.directory.appendingPathComponent("Reports/\(UUID().uuidString)")
        let inputs = root.appendingPathComponent("Inputs")
        func snapshot(_ runtime: RuntimeDescriptor, name: String) throws -> RuntimeDescriptor {
            guard let manifest = runtime.manifest else { throw LocalInferenceError.startup("検証用のマニフェストがありません。") }
            let destination = inputs.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in RuntimeManifest.requiredFiles + [RuntimeManifest.fileName] {
                try FileManager.default.copyItem(at: runtime.directory.appendingPathComponent(file), to: destination.appendingPathComponent(file))
            }
            try manifest.verifyFiles(in: destination)
            return try RuntimeDescriptor.load(directory: destination, origin: runtime.origin)
        }
        let frozenBaseline = try snapshot(baseline, name: "baseline")
        let frozenCandidate = try snapshot(candidate, name: "candidate")
        defer {
            try? FileManager.default.removeItem(at: inputs.appendingPathComponent("baseline"))
            try? FileManager.default.removeItem(at: inputs.appendingPathComponent("candidate"))
        }
        let corpusDestination = inputs.appendingPathComponent("Corpus")
        try FileManager.default.createDirectory(at: corpusDestination, withIntermediateDirectories: true)
        for file in Set(corpus.fixtures.map(\.image) + ["fixtures.json"]) {
            try FileManager.default.copyItem(at: corpus.directory.appendingPathComponent(file), to: corpusDestination.appendingPathComponent(file))
        }
        let frozenCorpus = try RuntimeRegressionCorpus.load(directory: corpusDestination)
        guard frozenCorpus.fingerprint == corpus.fingerprint else { throw LocalInferenceError.startup("原稿が検証開始時に変更されました。") }
        let base = try await evaluate(runtime: frozenBaseline, config: config, settings: settings, corpus: frozenCorpus, store: store,
                                      output: root.appendingPathComponent("baseline"), baseline: nil)
        try Task.checkCancellation()
        return try await evaluate(runtime: frozenCandidate, config: config, settings: settings, corpus: frozenCorpus, store: store,
                                  output: root.appendingPathComponent("candidate"), baseline: base)
    }
    private func evaluate(runtime: RuntimeDescriptor, config: LocalModelConfiguration, settings: OCRSettings, corpus: RuntimeRegressionCorpus,
                          store: RuntimeValidationStore, output: URL, baseline: RuntimeValidationRecord?) async throws -> RuntimeValidationRecord {
        guard let manifest = runtime.manifest else { throw LocalInferenceError.startup("回帰テストにはマニフェストが必要です。") }
        progress = "\(runtime.displayVersion): ファイルとモデルを照合中"
        let context = try await Task.detached {
            let urls = try config.resolve()
            try manifest.verifyFiles(in: runtime.directory)
            return try RuntimeValidationContext.make(manifest: manifest, model: urls.model, projector: urls.projector, settings: settings, fixturesFingerprint: corpus.fingerprint)
        }.value
        var record = RuntimeValidationRecord(runtimeID: manifest.id, context: context, status: .running, startedAt: Date())
        record.baselineRuntimeID = baseline?.runtimeID; record.baselinePages = baseline?.pages ?? []; record.reportDirectory = output.path
        try store.save(record)
        let worker = worker(runtime.directory, config)
        let clock = ContinuousClock()
        do {
            if let baseline { record.checks["baseline-passed"] = baseline.status == .passed }
            progress = "\(runtime.displayVersion): モデル読み込み"
            let start = clock.now; try await worker.load()
            record.loadSeconds = Self.seconds(start.duration(to: clock.now)); record.checks["load"] = true
            record.memorySamples.append(await worker.memory())
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: runtime.directory.appendingPathComponent(RuntimeManifest.fileName), to: output.appendingPathComponent(RuntimeManifest.fileName))
            let projectStore = try ProjectStore(url: output.appendingPathComponent("verification.aozoraocr"), create: true)
            var project = BookProject(); project.settings = settings
            for repetition in 0..<3 {
                for fixture in corpus.fixtures {
                    try Task.checkCancellation()
                    progress = "\(runtime.displayVersion): \(fixture.id) \(repetition + 1)/3"
                    var page = OCRPage(sourceURL: corpus.directory.appendingPathComponent(fixture.image), order: project.pages.count)
                    let start = clock.now
                    let response = try await worker.recognize(page, settings)
                    guard let result = response.result else { throw LocalInferenceError.startup("検証原稿のJSON応答が不正です。") }
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(result).write(to: output.appendingPathComponent("\(fixture.id)-\(repetition + 1).json"), options: .atomic)
                    let metric = RuntimeRegressionCorpus.metric(fixture: fixture, result: result, seconds: Self.seconds(start.duration(to: clock.now)))
                    record.pages.append(metric)
                    if !RuntimeRegressionCorpus.accepts(fixture: fixture, result: result, metric: metric) { record.failures.append("\(fixture.id)の精度基準に不合格です。CER誤り数: \(metric.characterErrors)、ルビ: \(metric.rubyMatched)/\(metric.rubyExpected)、種別: \(result.pageType.rawValue)、ページ番号一致: \(result.pageNumber == fixture.expected.pageNumber)、柱一致: \(result.runningHeaders == fixture.expected.runningHeaders)。応答は検証レポートのフォルダに保存しました。") }
                    page.result = result; page.rawResponse = response.rawResponse; page.status = .completed
                    project.pages.append(page); try projectStore.save(project)
                    guard try projectStore.load(BookProject.self) == project else { throw LocalInferenceError.startup("保存・再読込の結果が一致しません。") }
                    for (format, name) in [(ExportFormat.aozora, "result.txt"), (.markdown, "result.md")] {
                        let text = TextExporter.render(project: project, format: format)
                        guard !text.isEmpty else { throw LocalInferenceError.startup("書き出しが空です。") }
                        let url = output.appendingPathComponent(name)
                        try text.write(to: url, atomically: true, encoding: .utf8)
                        guard try String(contentsOf: url, encoding: .utf8) == text else { throw LocalInferenceError.startup("書き出しの読み戻しが一致しません。") }
                    }
                    record.checks["ocr-and-accuracy"] = record.failures.isEmpty; record.checks["save-reload-export"] = true
                    record.memorySamples.append(await worker.memory()); try store.save(record)
                }
            }
            let page = OCRPage(sourceURL: corpus.directory.appendingPathComponent(corpus.fixtures[0].image), order: 0)
            progress = "\(runtime.displayVersion): キャンセル・タイムアウト・再ロード"
            let request = Task { try await worker.recognize(page, settings) }
            defer { request.cancel() }
            try await Task.sleep(for: .milliseconds(200)); request.cancel()
            do { _ = try await request.value; throw LocalInferenceError.startup("キャンセル前に応答が完了し、中断を検証できませんでした。") }
            catch is CancellationError { record.checks["cancel"] = true }
            await worker.stop(); try await worker.load()
            var timeout = settings; timeout.timeout = 0.001; timeout.retries = 0
            do { _ = try await worker.recognize(page, timeout); throw LocalInferenceError.startup("タイムアウトを検証できませんでした。") }
            catch OCRClientError.disconnected { record.checks["timeout"] = true }
            await worker.stop(); try await worker.load()
            guard try await worker.interrupt() else { throw LocalInferenceError.startup("予期しない終了を検知できませんでした。") }
            record.checks["unexpected-exit"] = true
            try await worker.load(); await worker.stop(); try await worker.load()
            record.checks["release-reload"] = true
            record.memorySamples.append(await worker.memory())
            if let baseline {
                for fixture in corpus.fixtures {
                    let previous = baseline.pages.filter { $0.fixture == fixture.id }
                    let current = record.pages.filter { $0.fixture == fixture.id }
                    if previous.count != current.count || current.reduce(0, { $0 + $1.characterErrors }) > previous.reduce(0, { $0 + $1.characterErrors }) ||
                       current.reduce(0, { $0 + $1.rubyMatched }) < previous.reduce(0, { $0 + $1.rubyMatched }) ||
                       current.filter(\.pageNumberMatches).count < previous.filter(\.pageNumberMatches).count {
                        record.failures.append("\(fixture.id)の3回分の精度が基準ランタイムより悪化しました。")
                    }
                }
            }
            if let baseline, baseline.status != .passed {
                record.failures.append("基準ランタイムが不合格のため候補を合格にできません。\n" + baseline.failures.joined(separator: "\n"))
            }
            record.checks["ocr-and-accuracy"] = record.failures.isEmpty
            record.status = record.failures.isEmpty ? .passed : .failed
        } catch {
            record.status = .failed; record.failures.append(Task.isCancelled ? "検証をキャンセルしました。" : error.localizedDescription)
        }
        await worker.stop()
        record.completedAt = Date(); try store.save(record)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try encoder.encode(record).write(to: output.appendingPathComponent("report.json"), options: .atomic)
        let lines = ["# Runtime regression: \(runtime.displayVersion)", "Status: \(record.status.rawValue)",
                     "Environment: \(context.environment.chip), \(context.environment.osVersion)",
                     "Load seconds: \(record.loadSeconds ?? 0)", "Memory samples (app and owned inference processes): \(record.memorySamples)",
                     "Baseline: \(record.baselineRuntimeID ?? "reference fixtures")"] +
                    record.pages.map { "\($0.fixture): \($0.seconds)s; errors \($0.characterErrors)/\($0.referenceCharacters); ruby \($0.rubyMatched)/\($0.rubyExpected); page number matched: \($0.pageNumberMatches)" } + record.failures
        try lines.joined(separator: "\n\n").write(to: output.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
        if Task.isCancelled { throw CancellationError() }
        return record
    }
    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
