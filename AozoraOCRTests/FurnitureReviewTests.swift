import Foundation
import AppKit
import Testing
@testable import AozoraOCR

struct FurnitureReviewTests {
    private func page(_ number: Int, header: String = "書名", recognized: String? = "書名", pageNumber: String? = nil) -> OCRPage {
        var value = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/furniture-\(number).jpg"), order: number)
        value.result = OCRResult(pageType: .body, pageNumber: pageNumber, runningHeaders: [header], blocks: [TextBlock(type: .paragraph, text: "本文です。")])
        value.layoutRegions = [LayoutRegion(rect: CGRect(x: 0.60, y: 0.03, width: 0.25, height: 0.02), kind: "topCandidate", text: recognized)]
        if let pageNumber { value.layoutRegions.append(LayoutRegion(rect: CGRect(x: 0.08, y: 0.03, width: 0.08, height: 0.02), kind: "topCandidate", text: pageNumber)) }
        return value
    }
    @Test func repeatedHeaderRequiresMatchingImageTextOnSeparatePages() {
        var pages = [page(1), page(2, recognized: "別の文字")]
        PageReview.assess(&pages)
        #expect(pages.allSatisfy { $0.heldTexts.contains("書名") })
        pages[1].layoutRegions[0].text = "書名"
        PageReview.assess(&pages)
        #expect(pages.allSatisfy { !$0.heldTexts.contains("書名") })
    }
    @Test func consecutiveNumbersNeedImageEvidenceAndProtectBodyNumbers() {
        var pages = [page(1, pageNumber: "101"), page(2, pageNumber: "102")]
        pages[1].layoutRegions[1].text = nil
        PageReview.assess(&pages)
        #expect(pages[0].heldTexts.contains("101"))
        #expect(pages[1].heldTexts.contains("102"))
        pages[1].layoutRegions[1].text = "102"
        PageReview.assess(&pages)
        #expect(!pages[0].heldTexts.contains("101"))
        #expect(!pages[1].heldTexts.contains("102"))
        pages[0].result?.blocks[0].text = "101人が集まった。"
        PageReview.assess(&pages)
        #expect(pages[0].heldTexts.contains("101"))
        #expect(pages[0].result?.blocks[0].text == "101人が集まった。")
    }
    @Test func alternatingHeadersAndPageNumbersUseParityAndPosition() {
        var pages = (0..<4).map { index -> OCRPage in
            let header = index.isMultiple(of: 2) ? "奇数柱" : "偶数柱"
            let number = String(101 + index)
            var value = page(index + 1, header: header, recognized: header, pageNumber: number)
            value.layoutRegions[0].rect.origin.x = index.isMultiple(of: 2) ? 0.60 : 0.15
            value.layoutRegions[1].rect.origin.x = index.isMultiple(of: 2) ? 0.08 : 0.84
            return value
        }
        PageReview.assess(&pages)
        #expect(pages.allSatisfy { $0.heldTexts.isEmpty })
        pages[3].result?.pageNumber = "201"
        pages[3].layoutRegions[1].text = "201"
        PageReview.assess(&pages)
        #expect(pages[3].heldTexts.contains("201"))
        #expect(!pages[2].heldTexts.contains("103"))
    }
    @Test func punctuatedNumberDoesNotMatchImageDigits() {
        var first = page(1, pageNumber: ": 101")
        first.layoutRegions[1].text = "101"
        let second = page(2, pageNumber: "102")
        var pages = [first, second]
        PageReview.assess(&pages)
        #expect(pages[0].heldTexts.contains(": 101"))
        #expect(pages[1].heldTexts.contains("102"))
    }
    @Test func repeatedDialogueAndChapterTextArePreserved() {
        var pages = [page(1, header: "「おはよう」", recognized: "「おはよう」"), page(2, header: "「おはよう」", recognized: "「おはよう」")]
        PageReview.assess(&pages)
        #expect(pages.allSatisfy { $0.heldTexts.contains("「おはよう」") })
        pages = [page(1, header: "第一章", recognized: "第一章"), page(2, header: "第一章", recognized: "第一章")]
        pages[0].result?.blocks = [TextBlock(type: .heading, text: "第一章")]
        PageReview.assess(&pages)
        #expect(pages.allSatisfy { $0.heldTexts.contains("第一章") })
    }
    @Test func excludedManualAndDuplicatePeersCannotCorroborate() {
        var first = page(1)
        var peer = page(2)
        peer.status = .excluded
        var pages = [first, peer]; PageReview.assess(&pages)
        #expect(pages[0].heldTexts.contains("書名"))
        peer = page(2); peer.restoredTexts = ["書名"]
        pages = [first, peer]; PageReview.assess(&pages)
        #expect(pages[0].heldTexts.contains("書名"))
        peer = page(2); peer.result?.runningHeaders = []; peer.heldTexts = ["書名"]
        pages = [first, peer]; PageReview.assess(&pages)
        #expect(pages[0].heldTexts.contains("書名"))
        peer = page(2); peer.sourceURL = first.sourceURL
        pages = [first, peer]; PageReview.assess(&pages)
        #expect(pages[0].heldTexts.contains("書名"))
        first.reviewConfirmed = true; first.heldTexts = ["手動保留"]
        pages = [first, page(2)]; PageReview.assess(&pages)
        #expect(pages[0].heldTexts == ["手動保留"])
    }
    @Test func staleRotatedOrCroppedEvidenceIsNotUsed() {
        for variant in 0..<4 {
            var first = page(1); let second = page(2)
            switch variant {
            case 0: first.rotation = 90
            case 1: first.deskewAngle = 1
            case 2: first.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
            default: first.reviewReasons = ["furnitureAnalysis"]
            }
            var pages = [first, second]; PageReview.assess(&pages)
            #expect(pages.allSatisfy { $0.heldTexts.contains("書名") })
        }
    }
    @Test func inferredFrontMatterRequiresReviewWithoutDeletingBody() {
        var first = page(1); first.suggestedPageType = .cover
        let original = first.result
        var pages = [first]; PageReview.assess(&pages)
        #expect(pages[0].needsReview)
        #expect(pages[0].reviewReasons.contains("pageType"))
        #expect(pages[0].result == original)
        #expect(pages[0].heldTexts.contains("書名"))
        pages[0].pageTypeOverride = .body
        PageReview.assess(&pages)
        #expect(!pages[0].reviewReasons.contains("pageType"))
    }
    @Test func detectsAndRecognizesIndependentUpperGroups() throws {
        let image = NSImage(size: NSSize(width: 1200, height: 1700))
        image.lockFocus(); NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1200, height: 1700).fill()
        let font = NSFont(name: "Hiragino Kaku Gothic ProN", size: 30) ?? NSFont.systemFont(ofSize: 30)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        ("101" as NSString).draw(at: NSPoint(x: 100, y: 1570), withAttributes: attributes)
        ("検証用の書名" as NSString).draw(at: NSPoint(x: 700, y: 1570), withAttributes: attributes)
        image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.95]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try jpeg.write(to: url)
        var original = try #require(ImageProcessor().importPages(urls: [url]).first)
        original.deskewAngle = 0.25
        original.result = OCRResult(pageType: .body, pageNumber: "101", runningHeaders: ["検証用の書名"])
        let candidates = original.layoutRegions.filter { $0.kind == "topCandidate" }
        #expect(candidates.count == 2)
        let recognized = try FurnitureRecognizer().recognize(page: original).compactMap(\.text)
        #expect(recognized.contains("101"))
        #expect(recognized.contains("検証用の書名"))
    }
}
