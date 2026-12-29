import Foundation

struct RuntimeRegressionCorpus: Sendable {
    struct Fixture: Codable, Sendable {
        let id: String
        let image: String
        let maximumCharacterErrors: Int
        let expected: OCRResult
        var allowMissingPageNumber: Bool? = nil
    }
    private struct Document: Decodable { let schemaVersion: Int; let fixtures: [Fixture] }
    let directory: URL
    let fixtures: [Fixture]
    let fingerprint: String
    static var bundledDirectory: URL { Bundle.main.resourceURL!.appendingPathComponent("RuntimeFixtures") }
    static func load(directory: URL = bundledDirectory) throws -> Self {
        let documentURL = directory.appendingPathComponent("fixtures.json")
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: documentURL))
        guard document.schemaVersion == 1, !document.fixtures.isEmpty,
              Set(document.fixtures.map(\.id)).count == document.fixtures.count else { throw LocalInferenceError.startup("検証原稿の定義が不正です。") }
        var identities = ["fixtures.json": try RuntimeManifest.sha256(documentURL)]
        for fixture in document.fixtures {
            guard RuntimeValidationStore.validID(fixture.id), RuntimeValidationStore.validID(fixture.image), fixture.maximumCharacterErrors >= 0 else { throw LocalInferenceError.startup("検証原稿のパス・基準が不正です。") }
            identities[fixture.image] = try RuntimeManifest.sha256(directory.appendingPathComponent(fixture.image))
        }
        return try Self(directory: directory.absoluteURL, fixtures: document.fixtures, fingerprint: RuntimeValidationContext.fingerprint(identities))
    }
    static func metric(fixture: Fixture, result: OCRResult, seconds: Double) -> RuntimePageMetric {
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "｜([^《｜\\n]+)《[^》\\n]+》", with: "$1", options: .regularExpression)
        }
        let reference = Array(plain(fixture.expected.blocks.map(\.text).joined()))
        let actual = Array(plain(result.blocks.map(\.text).joined()))
        var row = Array(0...actual.count)
        for (i, expected) in reference.enumerated() {
            var next = [i + 1]
            for (j, recognized) in actual.enumerated() {
                next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (expected == recognized ? 0 : 1)))
            }
            row = next
        }
        func rubies(_ blocks: [TextBlock]) -> [String] {
            let regex = try! NSRegularExpression(pattern: "｜([^《｜\\n]+)《([^》\\n]+)》")
            let text = blocks.map(\.text).joined(separator: "\n") as NSString
            return regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range) }
        }
        let expectedRuby = rubies(fixture.expected.blocks)
        var actualRuby = rubies(result.blocks)
        let matched = expectedRuby.filter { ruby in
            guard let index = actualRuby.firstIndex(of: ruby) else { return false }
            actualRuby.remove(at: index); return true
        }.count
        return RuntimePageMetric(fixture: fixture.id, seconds: seconds, characterErrors: row.last!, referenceCharacters: reference.count,
                                 rubyMatched: matched, rubyExpected: expectedRuby.count,
                                 blockTypesMatch: fixture.expected.blocks.map(\.type) == result.blocks.map(\.type), pageNumberMatches: result.pageNumber == fixture.expected.pageNumber)
    }
    static func accepts(fixture: Fixture, result: OCRResult, metric: RuntimePageMetric) -> Bool {
        metric.characterErrors <= fixture.maximumCharacterErrors && metric.rubyMatched == metric.rubyExpected && metric.blockTypesMatch &&
        result.pageType == fixture.expected.pageType && (result.pageNumber == fixture.expected.pageNumber || (fixture.allowMissingPageNumber == true && result.pageNumber == nil)) &&
        result.runningHeaders == fixture.expected.runningHeaders && result.continuesFromPreviousPage == fixture.expected.continuesFromPreviousPage &&
        result.continuesToNextPage == fixture.expected.continuesToNextPage && result.uncertainTexts.isEmpty
    }
}
