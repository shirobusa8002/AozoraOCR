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
