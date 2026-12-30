import AppKit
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

// The generated drawing has a 3-point frame and a white gap of at least
// 17 points before the first interior stroke on an 800 x 1000 canvas.
struct InkAudit: Encodable {
    let darkInterior, lostInterior, darkBorder, lostBorder: Int

    init?(source: URL, expected: CGRect, observed: CGRect) throws {
        guard Illustration.valid(expected), Illustration.valid(observed) else { return nil }
        let page = OCRPage(sourceURL: source, order: 0)
        let image = try IllustrationImage.render(page: page, item: .make(page: page))
        let w = image.width, h = image.height
        guard w * 5 == h * 4, w <= 4096,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                 bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let buffer = context.data else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        context.draw(image, in: canvas)
        let pixels = buffer.assumingMemoryBound(to: UInt8.self)
        let transform = CGAffineTransform(scaleX: CGFloat(w), y: CGFloat(h))
        let frame = expected.applying(transform)
        let inner = frame.insetBy(dx: CGFloat(w) * 4 / 800, dy: CGFloat(h) * 4 / 1000)
        let outer = frame.insetBy(dx: -CGFloat(w) * 2 / 800, dy: -CGFloat(h) * 2 / 1000)
        let crop = observed.applying(transform).integral.intersection(canvas)
        var inside = 0, outside = 0, missed = 0, clipped = 0
        for y in 0..<h {
            for x in 0..<w where pixels[y*w+x] < 128 {
                let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                if inner.contains(p) {
                    inside += 1
                    if !crop.contains(p) { missed += 1 }
                } else if outer.contains(p) {
                    outside += 1
                    if !crop.contains(p) { clipped += 1 }
                }
            }
        }
        darkInterior = inside
        lostInterior = missed
        darkBorder = outside
        lostBorder = clipped
    }
}

struct SyntheticAudit: Encodable {
    static let fixtureIDs = ["vertical-book-page", "illustration", "continued-start",
                             "continued-end", "blank", "mixed"]
    let page: Int
    let bodySHA256, sortedBodySHA256: String
    let measurement: Measurement
    let text: TextAudit
    let boundaryBefore: BoundaryAudit?
    let ink: InkAudit?

    static func run(pages: [FrozenPage], directory: URL, replies: [Reply]) throws -> [Self] {
        guard pages.map({ $0.fixture.id }) == fixtureIDs, replies.count == pages.count else {
            throw OCRClientError.invalidResponse
        }
        let results = try replies.map { try JSONDecoder().decode(OCRResult.self, from: Data($0.content.utf8)) }
        let sources = pages.map { directory.appendingPathComponent($0.fixture.image) }
        let boundary = BoundaryAudit(expected: pages[2...3].map { $0.fixture.expected },
                                     actual: Array(results[2...3]), sources: Array(sources[2...3]))
        return try pages.enumerated().map { i, frozen in
            let fixture = frozen.fixture
            var ink: InkAudit?
            if let expected = fixture.expected.illustrations, expected.count == 1,
               let actual = results[i].illustrations, actual.count == 1 {
                ink = try InkAudit(source: sources[i], expected: expected[0].rect, observed: actual[0].rect)
            }
            return SyntheticAudit(page: i + 1, bodySHA256: frozen.digest, sortedBodySHA256: frozen.sortedDigest,
                measurement: Measurement(replies[i], fixture: fixture),
                text: try TextAudit(reference: fixture, result: results[i]),
                boundaryBefore: i == 3 ? boundary : nil, ink: ink)
        }
    }
}
