import Foundation
import Testing
@testable import AozoraOCR

private func makeRunnableRuntime() throws -> (URL, RuntimeManifest, LocalModelConfiguration) {
    let (directory, old) = try makeRuntimeFixture()
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let supervisor = directory.appendingPathComponent("inference-supervisor")
    try FileManager.default.removeItem(at: supervisor)
    try FileManager.default.copyItem(at: root.appendingPathComponent(".build/inference/runtime/inference-supervisor"), to: supervisor)
    let server = directory.appendingPathComponent("llama-server")
    try Data("#!/bin/sh\nexec /bin/sleep 60\n".utf8).write(to: server)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
    var files: [String: String] = [:]
    for name in RuntimeManifest.requiredFiles { files[name] = try RuntimeManifest.sha256(directory.appendingPathComponent(name)) }
    let manifest = RuntimeManifest(schemaVersion: old.schemaVersion, id: old.id, tag: old.tag, commit: old.commit, sourceURL: old.sourceURL,
        sourceSHA256: old.sourceSHA256, minimumMacOS: old.minimumMacOS, builtAt: old.builtAt, buildOS: old.buildOS, architectures: old.architectures, files: files)
    try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent(RuntimeManifest.fileName))
    let model = directory.appendingPathComponent("model.gguf"); let projector = directory.appendingPathComponent("mmproj.gguf")
    try (Data("GGUF".utf8) + Data(repeating: 0, count: 28)).write(to: model)
    try FileManager.default.copyItem(at: model, to: projector)
    return (directory, manifest, LocalModelConfiguration(modelPath: model.path, projectorPath: projector.path))
}
private func successfulProbe(_ request: URLRequest) -> Data {
    request.url?.path == "/v1/models" ? Data("{\"data\":[{\"id\":\"aozora-muse-glimmer\"}]}".utf8) : Data("{}".utf8)
}
struct RuntimeManagerTests {
    @Test func onlyMatchingPassedRuntimeCanBeActivatedAndRolledBack() async throws {
        let (source, manifest, config) = try makeRunnableRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: root) }
        let catalog = RuntimeCatalog(directory: root.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in })
        let store = RuntimeValidationStore(directory: root.appendingPathComponent("Records"))
        let engine = LocalInferenceEngine(runtimeDirectory: source, probe: { successfulProbe($0) })
        let manager = RuntimeManager(catalog: catalog, records: store, engine: engine)
        _ = try await manager.register(source: source)
        await #expect(throws: LocalInferenceError.self) { try await manager.select(id: manifest.id, config: config, settings: OCRSettings()) }
        #expect(try catalog.selection().currentID == nil)
        let corpus = try RuntimeRegressionCorpus.load()
        let urls = try config.resolve()
        let context = try RuntimeValidationContext.make(manifest: manifest, model: urls.model, projector: urls.projector, settings: OCRSettings(), fixturesFingerprint: corpus.fingerprint)
        var record = RuntimeValidationRecord(runtimeID: manifest.id, context: context, status: .passed, startedAt: Date(), completedAt: Date())
        record.checks = Dictionary(uniqueKeysWithValues: RuntimeValidationRecord.requiredChecks.map { ($0, true) })
        record.pages = Array(repeating: RuntimePageMetric(fixture: "fixture", seconds: 1, characterErrors: 0, referenceCharacters: 1, rubyMatched: 1, rubyExpected: 1, blockTypesMatch: true), count: 3)
        try store.save(record)
        do {
            try await manager.select(id: manifest.id, config: config, settings: OCRSettings())
            #expect(try catalog.selection().currentID == manifest.id)
            #expect(try catalog.selection().previousID == "__bundled__")
            try await manager.select(id: "__bundled__", config: config, settings: OCRSettings())
            #expect(try catalog.selection().currentID == nil)
            #expect(try catalog.selection().previousID == manifest.id)
            var changed = OCRSettings(); changed.maxTokens = 1024
            await #expect(throws: LocalInferenceError.self) { try await manager.select(id: manifest.id, config: config, settings: changed) }
            #expect(try catalog.selection().currentID == nil)
            try (Data("GGUF".utf8) + Data(repeating: 1, count: 28)).write(to: urls.model)
            await #expect(throws: LocalInferenceError.self) { try await manager.select(id: manifest.id, config: config, settings: OCRSettings()) }
            #expect(try catalog.selection().currentID == nil)
        } catch { await engine.stop(); throw error }
        await engine.stop()
    }
    @Test func failedStartupKeepsPreviousSelectionAndRestartRequiresExplicitAction() async throws {
        let (source, manifest, config) = try makeRunnableRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: root) }
        let catalog = RuntimeCatalog(directory: root.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in })
        _ = try await catalog.register(source: source)
        let previous = RuntimeSelection(currentID: manifest.id, previousID: "__bundled__")
        try catalog.saveSelection(previous)
        let engine = LocalInferenceEngine(runtimeDirectory: source, startupTimeout: .milliseconds(100), probe: { _ in throw URLError(.cannotConnectToHost) })
        let manager = RuntimeManager(catalog: catalog, engine: engine)
        await #expect(throws: LocalInferenceError.self) { try await manager.select(id: "__bundled__", config: config, settings: OCRSettings()) }
        #expect(try catalog.selection() == previous)
        #expect(await engine.currentState() == .stopped)
        await engine.stop()
    }
}

extension RuntimeManagerTests {
    @Test func switchingIsRejectedWhileModelLoading() async throws {
        let (source, _, config) = try makeRunnableRuntime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: root) }
        let catalog = RuntimeCatalog(directory: root.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in })
        let engine = LocalInferenceEngine(runtimeDirectory: source, probe: { request in
            try await Task.sleep(for: .milliseconds(500)); return successfulProbe(request)
        })
        let manager = RuntimeManager(catalog: catalog, engine: engine)
        let loading = Task { try await manager.load(config: config, settings: OCRSettings()) }
        try await Task.sleep(for: .milliseconds(50))
        do {
            try await manager.select(id: "__bundled__", config: config, settings: OCRSettings())
            Issue.record("Switching must wait for model loading")
        } catch { #expect(error.localizedDescription.contains("終了を待ってください")) }
        #expect(try catalog.selection().currentID == nil)
        loading.cancel()
        do { try await loading.value; Issue.record("Expected cancelled model loading") }
        catch is CancellationError { }
        catch { Issue.record("Unexpected error: \(error)") }
        await engine.stop()
    }
}
