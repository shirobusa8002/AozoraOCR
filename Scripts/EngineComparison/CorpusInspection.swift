import CryptoKit
import Foundation

// Development-only inventory. A distinct JPEG is not proof of an independent,
// correctly transcribed scan. Never turn a coverage count into a pass record.
struct CorpusInspection: Encodable {
    let pages: Int
    let distinctPreparedImages: Int
    let meetsThirtyImageMinimum: Bool
    var duplicateOf: [[Int]] = []
    var invalidIllustrationsOnPages: [Int] = []
    var pagesWithReference: [String: Int] = [:]
    var adjacentContinuations = 0
    var adjacentBreaks = 0
    var inconsistentAfterPages: [Int] = []

    init(_ corpus: RuntimeRegressionCorpus, settings: OCRSettings = OCRSettings()) throws {
        pages = corpus.fixtures.count
        var seen = [SHA256.Digest: Int]()
        var previous: OCRResult?
        for (index, fixture) in corpus.fixtures.enumerated() {
            let number = index + 1
            let url = corpus.directory.appendingPathComponent(fixture.image)
            let page = OCRPage(sourceURL: url, order: index)
            let digest = try autoreleasepool {
                try SHA256.hash(data: ImageProcessor().prepareImage(page: page, settings: settings))
            }
            if let original = seen[digest] {
                duplicateOf.append([number, original])
            } else {
                seen[digest] = number
            }
            let expected = fixture.expected
            let images = expected.illustrations ?? []
            if images.contains(where: {
                $0.width <= 0 || $0.height <= 0 || !Illustration.valid($0.rect) ||
                !(0...expected.blocks.count).contains($0.beforeBlock)
            }) {
                invalidIllustrationsOnPages.append(number)
            }
            if let previous {
                if previous.continuesToNextPage != expected.continuesFromPreviousPage {
                    inconsistentAfterPages.append(index)
                } else if previous.continuesToNextPage {
                    adjacentContinuations += 1
                } else {
                    adjacentBreaks += 1
                }
            }
            previous = expected
            let text = expected.blocks.map(\.text).joined(separator: "\n")
            let features = [
                "chapter": expected.pageType == .chapter,
                "blank": expected.pageType == .blank,
                "pageNumber": expected.pageNumber != nil,
                "runningHeaders": !expected.runningHeaders.isEmpty,
                "dialogue": expected.blocks.contains { $0.type == .dialogue },
                "ruby": text.contains("｜") && text.contains("《") && text.contains("》"),
                "emphasis": text.contains("に傍点］"),
                "illustrationOnly": !images.isEmpty && expected.blocks.isEmpty,
                "mixedIllustration": !images.isEmpty && !expected.blocks.isEmpty
            ]
            for (feature, present) in features {
                pagesWithReference[feature, default: 0] += present ? 1 : 0
            }
        }
        distinctPreparedImages = seen.count
        meetsThirtyImageMinimum = seen.count >= 30
    }
}
