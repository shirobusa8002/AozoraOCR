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
