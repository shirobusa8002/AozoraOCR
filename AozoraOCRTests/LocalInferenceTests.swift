import Darwin
import Foundation
import Testing
@testable import AozoraOCR

private struct InferenceFixture {
    let directory: URL
    let config: LocalModelConfiguration
    init(script: String = "exec /bin/sleep 60") throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let supervisor = root.appendingPathComponent(".build/inference/runtime/inference-supervisor")
        try FileManager.default.copyItem(at: supervisor, to: directory.appendingPathComponent("inference-supervisor"))
        let server = directory.appendingPathComponent("llama-server")
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: server)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        let model = directory.appendingPathComponent("model.gguf")
        let projector = directory.appendingPathComponent("mmproj.gguf")
        let gguf = Data("GGUF".utf8) + Data(repeating: 0, count: 28)
        try gguf.write(to: model); try gguf.write(to: projector)
        config = LocalModelConfiguration(modelPath: model.path, projectorPath: projector.path)
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}
private actor ProbeCounter {
    var calls = 0
    func reply(_ request: URLRequest) throws -> Data {
        calls += 1
        #expect(request.url?.host == "127.0.0.1")
        if request.url?.path == "/v1/models" {
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
            return Data("{\"data\":[{\"id\":\"aozora-muse-glimmer\"}]}".utf8)
        }
        return Data("{\"status\":\"ok\"}".utf8)
    }
}
struct LocalInferenceTests {
    @Test func comparisonWorkerUsesTheSameModelArgumentsWithoutAListener() throws {
        let model = URL(fileURLWithPath: "/tmp/model.gguf")
        let projector = URL(fileURLWithPath: "/tmp/mmproj.gguf")
        let worker = try LocalInferenceEngine.launchArguments(model: model, projector: projector, manifest: nil, port: nil)
        var server = try LocalInferenceEngine.launchArguments(model: model, projector: projector, manifest: nil, port: 12345)
        #expect(Array(server[4..<8]) == ["--host", "127.0.0.1", "--port", "12345"])
        server.removeSubrange(4..<8)
        #expect(worker == server)
        #expect(!worker.contains("--port"))
        #expect(!worker.contains("--host"))
        #expect(!worker.contains("--reasoning-budget"))
    }

    @Test func oldSettingsRemainExternalAndNewSettingsAreEmbedded() throws {
        let data = Data("{\"endpoint\":\"http://localhost:1234\",\"model\":\"existing\",\"maxTokens\":2048}".utf8)
        let old = try JSONDecoder().decode(OCRSettings.self, from: data)
        #expect(old.backend == .external)
        #expect(old.endpoint == "http://localhost:1234")
        #expect(old.model == "existing")
        #expect(old.maxTokens == 2048)
        let settings = OCRSettings()
        #expect(settings.backend == .embedded)
        #expect(try JSONDecoder().decode(OCRSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }
    @Test func legacyProjectPreservesOCRAndProofreading() throws {
        var project = BookProject(title: "保存済み書籍", author: "著者")
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/legacy.jpg"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "校正済みの｜星《ほし》")])
        page.status = .completed; page.isProofread = true; page.reviewConfirmed = true
        project.pages = [page]
        let data = try JSONEncoder().encode(project)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var settings = try #require(json["settings"] as? [String: Any])
        settings.removeValue(forKey: "backend"); json["settings"] = settings
        let loaded = try JSONDecoder().decode(BookProject.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(loaded.settings.backend == .external)
        #expect(loaded.pages == project.pages)
        #expect(loaded.title == project.title)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: url) }
        try ProjectStore(url: url, create: true).save(loaded)
        #expect(try ProjectStore(url: url).load(BookProject.self) == loaded)
    }
    @Test func modelPreferencesRoundTripAndInvalidGGUFRejected() throws {
        let fixture = try InferenceFixture(); defer { fixture.remove() }
        let suite = "InferenceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        fixture.config.save(defaults: defaults)
        #expect(LocalModelConfiguration.load(defaults: defaults) == fixture.config)
        let urls = try fixture.config.resolve()
        try LocalModelConfiguration.validateGGUF(urls.model)
        try Data(repeating: 1, count: 32).write(to: urls.model)
        #expect(throws: LocalInferenceError.self) { try LocalModelConfiguration.validateGGUF(urls.model) }
    }
    @Test func concurrentStartsShareProcessAndStopAllowsRestart() async throws {
        let fixture = try InferenceFixture(); defer { fixture.remove() }
        let probes = ProbeCounter()
        let engine = LocalInferenceEngine(runtimeDirectory: fixture.directory, probe: { try await probes.reply($0) })
        async let first = engine.ensureReady(configuration: fixture.config)
        async let second = engine.ensureReady(configuration: fixture.config)
        let (a, b) = try await (first, second)
        #expect(a.endpoint == b.endpoint)
        #expect(a.token == b.token)
        #expect(await probes.calls == 2)
        #expect(await engine.currentState() == .ready)
        await engine.stop()
        #expect(await engine.currentState() == .stopped)
        let restarted = try await engine.ensureReady(configuration: fixture.config)
        #expect(restarted.token != a.token)
        await engine.stop()
    }
    @Test func restartWaitsForPreviousServerToExit() async throws {
        let fixture = try InferenceFixture()
        defer { fixture.remove() }
        let pidFile = fixture.directory.appendingPathComponent("server.pid")
        let body = "#!/bin/sh\necho $$ > \"" + pidFile.path + "\"\ntrap '' TERM\nexec /bin/sleep 60\n"
        try Data(body.utf8).write(to: fixture.directory.appendingPathComponent("llama-server"))
        let probes = ProbeCounter()
        let engine = LocalInferenceEngine(runtimeDirectory: fixture.directory, probe: { try await probes.reply($0) })
        do {
            _ = try await engine.ensureReady(configuration: fixture.config)
            for _ in 0..<100 {
                if FileManager.default.fileExists(atPath: pidFile.path) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            let stop = Task { await engine.stop() }
            for _ in 0..<100 {
                if await engine.currentState() == .stopping { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            _ = try await engine.ensureReady(configuration: fixture.config)
            #expect(kill(pid, 0) == -1)
            await stop.value
            #expect(await engine.currentState() == .ready)
        } catch { await engine.stop(); throw error }
        await engine.stop()
    }
    @Test func startupCancellationAndTimeoutReleaseProcess() async throws {
        let fixture = try InferenceFixture(); defer { fixture.remove() }
        let engine = LocalInferenceEngine(runtimeDirectory: fixture.directory, startupTimeout: .milliseconds(400), probe: { _ in throw URLError(.cannotConnectToHost) })
        await #expect(throws: LocalInferenceError.self) { try await engine.ensureReady(configuration: fixture.config) }
        #expect(await engine.currentState() == .failed)
        let task = Task { try await engine.ensureReady(configuration: fixture.config) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do { _ = try await task.value; Issue.record("Expected cancellation") }
        catch is CancellationError { }
        catch { Issue.record("Unexpected error: \(error)") }
        await engine.stop()
        #expect(await engine.currentState() == .stopped)
    }
    @Test func largeDiagnosticOutputDoesNotBlockStartup() async throws {
        let fixture = try InferenceFixture()
        defer { fixture.remove() }
        let ready = fixture.directory.appendingPathComponent("ready")
        let script = "#!/bin/sh\ncd \"" + fixture.directory.path + "\"\n/bin/dd if=/dev/zero bs=65536 count=32 >&2 2>/dev/null\ntouch ready\nexec /bin/sleep 60\n"
        try Data(script.utf8).write(to: fixture.directory.appendingPathComponent("llama-server"))
        let engine = LocalInferenceEngine(runtimeDirectory: fixture.directory, startupTimeout: .seconds(5), probe: { request in
            guard FileManager.default.fileExists(atPath: ready.path) else { throw URLError(.cannotConnectToHost) }
            if request.url?.path == "/v1/models" { return Data("{\"data\":[{\"id\":\"aozora-muse-glimmer\"}]}".utf8) }
            return Data("{}".utf8)
        })
        do {
            _ = try await engine.ensureReady(configuration: fixture.config)
            #expect(await engine.currentState() == .ready)
        } catch { await engine.stop(); throw error }
        await engine.stop()
    }
    @Test func bindConflictRetriesWithNewProcess() async throws {
        let fixture = try InferenceFixture()
        defer { fixture.remove() }
        let marker = fixture.directory.appendingPathComponent("second-start")
        let ready = fixture.directory.appendingPathComponent("ready")
        let body = "#!/bin/sh\ncd \"" + fixture.directory.path + "\"\nif [ ! -f second-start ]; then touch second-start; echo 'Address already in use' >&2; exit 1; fi\ntouch ready\nexec /bin/sleep 60\n"
        try Data(body.utf8).write(to: fixture.directory.appendingPathComponent("llama-server"))
        let engine = LocalInferenceEngine(runtimeDirectory: fixture.directory, probe: { request in
            guard FileManager.default.fileExists(atPath: ready.path) else { throw URLError(.cannotConnectToHost) }
            if request.url?.path == "/v1/models" { return Data("{\"data\":[{\"id\":\"aozora-muse-glimmer\"}]}".utf8) }
            return Data("{}".utf8)
        })
        do {
            _ = try await engine.ensureReady(configuration: fixture.config)
            #expect(FileManager.default.fileExists(atPath: marker.path))
            #expect(await engine.currentState() == .ready)
        } catch { await engine.stop(); throw error }
        await engine.stop()
    }
    @Test func processFailureAndMissingModelAreReported() async throws {
        let fixture = try InferenceFixture(script: "echo 'unsupported model architecture' >&2; exit 1")
        defer { fixture.remove() }
        let engine = LocalInferenceEngine(runtimeDirectory: fixture.directory, probe: { _ in throw URLError(.cannotConnectToHost) })
        do { _ = try await engine.ensureReady(configuration: fixture.config); Issue.record("Expected failure") }
        catch { #expect(error.localizedDescription.contains("unsupported model architecture")) }
        #expect(await engine.currentState() == .failed)
        await #expect(throws: LocalInferenceError.self) { try await engine.ensureReady(configuration: LocalModelConfiguration()) }
        await engine.stop()
    }
}
