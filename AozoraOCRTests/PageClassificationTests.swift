import AppKit
import Foundation
import ImageIO
import Testing
@testable import AozoraOCR

@MainActor
struct PageClassificationTests {
    private func image(_ url: URL, width: Int, height: Int, color: CGColor) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
    private func package(_ pages: [OCRPage]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        try ProjectStore(url: url, create: true).save(BookProject(pages: pages))
        return url
    }
    @Test func frontMatterHintsAreConservativeAndLeavePagesPending() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let portrait = directory.appendingPathComponent("portrait.png")
        let spread = directory.appendingPathComponent("wide.png")
        let grayscale = directory.appendingPathComponent("gray.png")
        try image(portrait, width: 100, height: 150, color: CGColor(red: 0.7, green: 0.2, blue: 0.1, alpha: 1))
        try image(spread, width: 180, height: 100, color: CGColor(red: 0.1, green: 0.4, blue: 0.8, alpha: 1))
        try image(grayscale, width: 100, height: 150, color: CGColor(gray: 0.3, alpha: 1))
        #expect(PageTypeClassifier.suggest(url: portrait, sourceIndex: 0) == .cover)
        #expect(PageTypeClassifier.suggest(url: spread, sourceIndex: 3) == .frontispiece)
        #expect(PageTypeClassifier.suggest(url: grayscale, sourceIndex: 0) == nil)
        #expect(PageTypeClassifier.suggest(url: portrait, sourceIndex: 12) == nil)
        let initial = [OCRPage(sourceURL: portrait, order: 0), OCRPage(sourceURL: grayscale, order: 1), OCRPage(sourceURL: spread, order: 2)]
        let result = PageTypeClassifier.classifyImported(initial)
        #expect(result.map(\.status) == [.pending, .pending, .pending])
        #expect(result[0].needsReview && result[0].reviewReasons.contains("pageType"))
        #expect(result[1].suggestedPageType == nil)
        #expect(result[2].suggestedPageType == .frontispiece)
        #expect(result.allSatisfy { $0.result == nil })
    }
    @Test func oldProjectWithoutNewKeysDecodes() throws {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/image.jpg"), order: 0)
        page.suggestedPageType = .cover; page.pageTypeOverride = .body
        page.layoutRegions = [LayoutRegion(rect: CGRect(x: 0.1, y: 0.02, width: 0.1, height: 0.03), kind: "topCandidate", text: "柱")]
        let data = try JSONEncoder().encode(BookProject(pages: [page]))
        var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var pages = try #require(root["pages"] as? [[String: Any]])
        pages[0].removeValue(forKey: "suggestedPageType"); pages[0].removeValue(forKey: "pageTypeOverride")
        var regions = try #require(pages[0]["layoutRegions"] as? [[String: Any]])
        regions[0].removeValue(forKey: "text"); pages[0]["layoutRegions"] = regions; root["pages"] = pages
        let loaded = try JSONDecoder().decode(BookProject.self, from: JSONSerialization.data(withJSONObject: root))
        #expect(loaded.pages[0].suggestedPageType == nil)
        #expect(loaded.pages[0].pageTypeOverride == nil)
        #expect(loaded.pages[0].layoutRegions[0].text == nil)
    }
    @Test func manualTypeAndFurnitureKeepOtherReviewReasons() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/image.jpg"), order: 0)
        page.suggestedPageType = .cover; page.isProofread = true
        page.result = OCRResult(pageType: .body, runningHeaders: ["候補"], blocks: [TextBlock(type: .paragraph, text: "本文")])
        page.reviewReasons = ["pageType", "paragraph"]; page.needsReview = true
        let model = ProjectViewModel(); model.project.pages = [page]; model.selectedID = page.id
        model.setPageType(.body)
        #expect(model.project.pages[0].pageTypeOverride == .body)
        #expect(!model.project.pages[0].reviewReasons.contains("pageType"))
        #expect(model.project.pages[0].reviewReasons.contains("paragraph"))
        #expect(model.project.pages[0].needsReview)
        model.classifyCandidate("候補", as: "保留")
        #expect(model.project.pages[0].heldTexts == ["候補"])
        model.classifyCandidate("候補", as: "復元")
        #expect(model.project.pages[0].restoredTexts == ["候補"])
        model.classifyCandidate("候補", as: "除外")
        #expect(model.project.pages[0].excludedTexts == ["候補"])
        #expect(model.project.pages[0].reviewReasons.contains("paragraph"))
        #expect(model.project.pages[0].needsReview)
        #expect(model.project.pages[0].result?.blocks.first?.text == "本文")
    }
    @Test func candidateStillRunsOCRAndPreservesText() async throws {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/image.jpg"), order: 0)
        page.suggestedPageType = .cover; page.needsReview = true; page.reviewReasons = ["pageType"]
        let url = try package([page]); defer { try? FileManager.default.removeItem(at: url) }
        let model = ProjectViewModel(reconstruct: { _ in Issue.record("Cover candidate must not be paragraph-reconstructed"); throw CocoaError(.fileReadUnknown) }, recognize: { _, _ in
            OCRResponse(result: OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "文字")]), rawResponse: "raw", needsReview: false)
        })
        model.open(url); model.start()
        while model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages[0].status == .completed)
        #expect(model.project.pages[0].result?.blocks.first?.text == "文字")
        #expect(model.project.pages[0].needsReview)
        #expect(model.project.pages[0].rawResponse == "raw")
    }
    @Test func explicitReOCRKeepsManualFurnitureDecisions() async throws {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/image.jpg"), order: 0)
        page.status = .completed; page.result = OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "旧本文")])
        page.heldTexts = ["保留"]; page.restoredTexts = ["復元"]; page.excludedTexts = ["除外"]
        let url = try package([page]); defer { try? FileManager.default.removeItem(at: url) }
        let model = ProjectViewModel(reconstruct: { page in ParagraphReconstruction(result: page.result!, changed: false, needsReview: false, diagnostics: []) }, recognize: { _, _ in
            OCRResponse(result: OCRResult(pageType: .body, runningHeaders: ["保留", "復元", "除外"], blocks: [TextBlock(type: .paragraph, text: "新本文")]), rawResponse: "new", needsReview: false)
        })
        model.open(url); model.retrySelected(); model.start(only: page.id)
        while model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        let final = model.project.pages[0]
        #expect(final.heldTexts == ["保留"])
        #expect(final.restoredTexts == ["復元"])
        #expect(final.excludedTexts == ["除外"])
        #expect(final.result?.runningHeaders.isEmpty == true)
        #expect(final.result?.blocks.first?.text == "新本文")
    }
    @Test func excludingEvidenceReevaluatesOtherPages() {
        var pages = (0..<2).map { OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/\($0).jpg"), order: $0) }
        for i in pages.indices {
            pages[i].status = .completed
            pages[i].result = OCRResult(pageType: .body, runningHeaders: ["柱"], blocks: [TextBlock(type: .paragraph, text: "本文")])
            pages[i].layoutRegions = [LayoutRegion(rect: CGRect(x: 0.1, y: 0.02, width: 0.1, height: 0.03), kind: "topCandidate", text: "柱")]
        }
        PageReview.assess(&pages); #expect(pages[0].heldTexts.isEmpty)
        let model = ProjectViewModel(); model.project.pages = pages; model.selectedID = pages[1].id
        model.toggleSelectedExclusion()
        #expect(model.project.pages[0].heldTexts == ["柱"])
        model.toggleSelectedExclusion()
        #expect(model.project.pages[0].heldTexts.isEmpty)
        #expect(model.project.pages[1].status == .completed)
    }
    @Test func failedReassessmentKeepsOldEvidenceButInvalidatesIt() async throws {
        var pages = (0..<2).map { OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/nonexistent-\(UUID().uuidString).jpg"), order: $0) }
        for i in pages.indices {
            pages[i].status = .completed
            pages[i].result = OCRResult(pageType: .body, runningHeaders: ["柱"], blocks: [TextBlock(type: .paragraph, text: "本文")])
            pages[i].layoutRegions = [LayoutRegion(rect: CGRect(x: 0.1, y: 0.02, width: 0.1, height: 0.03), kind: "topCandidate", text: "柱")]
        }
        PageReview.assess(&pages); #expect(pages[1].heldTexts.isEmpty)
        let model = ProjectViewModel(); model.project.pages = pages; model.selectedID = pages[0].id
        model.reassessExisting(selectedOnly: true)
        while model.isReconstructing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages[0].layoutRegions[0].text == "柱")
        #expect(model.project.pages[0].reviewReasons.contains("furnitureAnalysis"))
        #expect(model.project.pages[0].result?.blocks.first?.text == "本文")
        #expect(model.project.pages[1].heldTexts == ["柱"])
    }
}
