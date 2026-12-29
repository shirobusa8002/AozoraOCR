import Foundation
import Testing
@testable import AozoraOCR

struct RuntimeRegressionTests {
    @Test func knownWhitespaceErrorsAreCountedAndUUIDsAreIgnored() throws {
        let corpus = try RuntimeRegressionCorpus.load()
        let fixture = try #require(corpus.fixtures.first)
        var result = fixture.expected
        result.blocks = result.blocks.map { TextBlock(type: $0.type, text: $0.text) }
        let identical = RuntimeRegressionCorpus.metric(fixture: fixture, result: result, seconds: 1)
        #expect(identical.characterErrors == 0)
        #expect(RuntimeRegressionCorpus.accepts(fixture: fixture, result: result, metric: identical))
        for i in result.blocks.indices { result.blocks[i].text = result.blocks[i].text.replacingOccurrences(of: "　", with: "") }
        let changed = RuntimeRegressionCorpus.metric(fixture: fixture, result: result, seconds: 2)
        #expect(changed.characterErrors == 3)
        #expect(!RuntimeRegressionCorpus.accepts(fixture: fixture, result: result, metric: changed))
        #expect(try RuntimeRegressionCorpus.load().fingerprint == corpus.fingerprint)
    }
    @Test func knownMissingPageNumberIsRecordedButWrongNumberIsRejected() throws {
        let fixture = try #require(RuntimeRegressionCorpus.load().fixtures.first)
        var result = fixture.expected; result.pageNumber = nil
        let missing = RuntimeRegressionCorpus.metric(fixture: fixture, result: result, seconds: 0)
        #expect(!missing.pageNumberMatches)
        #expect(RuntimeRegressionCorpus.accepts(fixture: fixture, result: result, metric: missing))
        result.pageNumber = "129"
        #expect(!RuntimeRegressionCorpus.accepts(fixture: fixture, result: result, metric: RuntimeRegressionCorpus.metric(fixture: fixture, result: result, seconds: 0)))
    }
    @Test func fixtureProjectsRoundTripWithoutChangingResults() throws {
        let corpus = try RuntimeRegressionCorpus.load()
        let fixture = corpus.fixtures[0]
        var page = OCRPage(sourceURL: corpus.directory.appendingPathComponent(fixture.image), order: 0)
        page.result = fixture.expected; page.rawResponse = "{}"; page.status = .completed
        var project = BookProject(); project.pages = [page]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ProjectStore(url: directory, create: true)
        try store.save(project)
        let loaded = try store.load(BookProject.self)
        #expect(loaded.settings == project.settings)
        #expect(loaded.pages[0].result == project.pages[0].result)
        #expect(loaded.pages[0].sourceURL == project.pages[0].sourceURL)
        #expect(loaded.pages == project.pages)
    }
    @Test func missingRubyDialogueAndPageNumbersFailRegression() throws {
        let fixture = try #require(RuntimeRegressionCorpus.load().fixtures.first)
        var result = fixture.expected
        result.pageNumber = nil
        result.blocks[2].type = .paragraph
        result.blocks[1].text = result.blocks[1].text.replacingOccurrences(of: "｜星空《ほしぞら》", with: "星空")
        let metric = RuntimeRegressionCorpus.metric(fixture: fixture, result: result, seconds: 0)
        #expect(metric.rubyMatched == 0)
        #expect(!metric.blockTypesMatch)
        #expect(!RuntimeRegressionCorpus.accepts(fixture: fixture, result: result, metric: metric))
    }
}

private actor RegressionTrace {
    var active: String?
    var overlapping = false
    func load(_ id: String) { if let active, active != id { overlapping = true }; active = id }
    func stop(_ id: String) { if active == id { active = nil } }
}
extension RuntimeRegressionTests {
    @Test func comparisonProducesReportsAndRejectsAccuracyRegression() async throws {
        for regress in [false, true] {
            let (baseURL, _) = try makeRuntimeFixture()
            let (candidateURL, _) = try makeRuntimeFixture()
            defer { try? FileManager.default.removeItem(at: baseURL); try? FileManager.default.removeItem(at: candidateURL) }
            let model = baseURL.appendingPathComponent("model.gguf"); try Data("model".utf8).write(to: model)
            let projector = baseURL.appendingPathComponent("mmproj.gguf"); try Data("mmproj".utf8).write(to: projector)
            let config = LocalModelConfiguration(modelPath: model.path, projectorPath: projector.path)
            let corpus = try RuntimeRegressionCorpus.load()
            let expected = corpus.fixtures[0].expected
            let trace = RegressionTrace()
            let runner = RuntimeRegressionRunner(worker: { directory, _ in
                let id = directory.path
                return RuntimeRegressionWorker(load: { await trace.load(id) }, recognize: { _, settings in
                    if settings.timeout < 0.01 { throw OCRClientError.disconnected("test timeout") }
                    try await Task.sleep(for: .milliseconds(250))
                    var result = expected
                    if regress && directory.lastPathComponent == "candidate" { result.blocks[0].text += "x" }
                    return OCRResponse(result: result, rawResponse: "{}", needsReview: false)
                }, stop: { await trace.stop(id) }, interrupt: { await trace.stop(id); return true }, memory: { 1234 })
            })
            let store = RuntimeValidationStore(directory: baseURL.appendingPathComponent("records"))
            let result = try await runner.run(baseline: RuntimeDescriptor.load(directory: baseURL), candidate: RuntimeDescriptor.load(directory: candidateURL),
                                              config: config, settings: OCRSettings(), corpus: corpus, store: store)
            #expect(result.status == (regress ? .failed : .passed), "\(result.failures)")
            #expect(!result.pages.isEmpty)
            #expect(await !trace.overlapping)
            #expect(await trace.active == nil)
            #expect(FileManager.default.fileExists(atPath: result.reportDirectory! + "/report.json"))
            #expect(FileManager.default.fileExists(atPath: result.reportDirectory! + "/report.md"))
            if !regress {
                #expect(result.pages.count == 3)
                #expect(result.checks["cancel"] == true)
                #expect(result.checks["timeout"] == true)
                #expect(result.checks["unexpected-exit"] == true)
            }
        }
    }
}
