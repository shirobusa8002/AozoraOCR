import Foundation

// Diagnostic counts only. Keep the strict RuntimeRegressionCorpus score intact.
struct TextAudit: Encodable {
    let bodyErrors, bodyLength, expectedMarks, matchedMarks, extraMarks: Int
    let expectedImages: Int
    let detectedImages: Int?

    private struct Mark: Equatable {
        let block: Int
        let target: String
        let occurrence: Int
    }

    init(reference: RuntimeRegressionCorpus.Fixture, result: OCRResult) throws {
        let pattern = try NSRegularExpression(pattern: "［＃「([^」\\n]+)」に傍点］")
        func split(_ input: OCRResult) -> (OCRResult, [Mark]) {
            var value = input
            var marks: [Mark] = []
            for (i, block) in input.blocks.enumerated() {
                let text = block.text as NSString
                var plain = "", offset = 0
                for match in pattern.matches(in: block.text, range: NSRange(location: 0, length: text.length)) {
                    plain += text.substring(with: NSRange(location: offset, length: match.range.location - offset))
                    let target = text.substring(with: match.range(at: 1))
                    let occurrence = plain.hasSuffix(target) ? plain.components(separatedBy: target).count - 1 : -1
                    marks.append(Mark(block: i, target: target, occurrence: occurrence))
                    offset = NSMaxRange(match.range)
                }
                value.blocks[i].text = plain + text.substring(from: offset)
            }
            return (value, marks)
        }
        let (expected, marks) = split(reference.expected)
        let (actual, detected) = split(result)
        let fixture = RuntimeRegressionCorpus.Fixture(id: reference.id, image: reference.image,
            maximumCharacterErrors: reference.maximumCharacterErrors, expected: expected)
        let score = RuntimeRegressionCorpus.metric(fixture: fixture, result: actual, seconds: 0)
        bodyErrors = score.characterErrors
        bodyLength = score.referenceCharacters
        var remaining = detected
        for mark in marks where mark.occurrence > 0 {
            if let index = remaining.firstIndex(of: mark) { remaining.remove(at: index) }
        }
        expectedMarks = marks.count
        matchedMarks = detected.count - remaining.count
        extraMarks = remaining.count
        expectedImages = reference.expected.illustrations?.count ?? 0
        detectedImages = result.illustrations?.count
    }
}

// Compare actual output with separate page exports, preserving image IDs.
// Restrict this check to adjacent single-paragraph pages with a known boundary.
struct BoundaryAudit: Encodable {
    struct Output: Encodable {
        let txtJoined, markdownJoined: Bool?
        init(_ pages: [OCRPage]) {
            func joined(_ format: ExportFormat, separator: String) -> Bool? {
                func render(_ pages: [OCRPage]) -> String {
                    TextExporter.render(project: BookProject(pages: pages), format: format)
                }
                let left = render([pages[0]]), right = render([pages[1]])
                guard left.hasSuffix("\n"), !right.isEmpty else { return nil }
                let both = render(pages), prefix = String(left.dropLast())
                if both == prefix + right { return true }
                if both == prefix + separator + right { return false }
                return nil
            }
            txtJoined = joined(.aozora, separator: "\n")
            markdownJoined = joined(.markdown, separator: "\n\n")
        }
    }
    let reference, observed, correctedFlags, correctedFlagsAndImages: Output
    let outgoing, incoming: Bool

    init?(expected: [OCRResult], actual: [OCRResult], sources: [URL]) {
        guard expected.count == 2, actual.count == 2, sources.count == 2,
              expected.allSatisfy({ $0.blocks.map(\.type) == [.paragraph] }),
              expected[0].continuesToNextPage == expected[1].continuesFromPreviousPage else { return nil }
        func export(_ pair: [OCRResult]) -> Output {
            Output(pair.enumerated().map { i, result in
                var page = OCRPage(sourceURL: sources[i], order: i)
                page.result = result
                page.registerIllustrations(from: result)
                return page
            })
        }
        reference = export(expected)
        observed = export(actual)
        outgoing = actual[0].continuesToNextPage
        incoming = actual[1].continuesFromPreviousPage
        // Isolate two independent export blockers without editing the OCR result.
        var copy = actual
        copy[0].continuesToNextPage = expected[0].continuesToNextPage
        copy[1].continuesFromPreviousPage = expected[1].continuesFromPreviousPage
        correctedFlags = export(copy)
        for i in copy.indices { copy[i].illustrations = expected[i].illustrations }
        correctedFlagsAndImages = export(copy)
    }
}
