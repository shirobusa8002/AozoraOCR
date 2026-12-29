import Testing
import Foundation
import AppKit
@testable import AozoraOCR

struct ServiceTests {
    @Test func rubyAndContinuation() {
        var first = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.jpg"), order: 0)
        first.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "　｜星空《ほしぞら》を見")], continuesToNextPage: true)
        var second = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/2.jpg"), order: 1)
        second.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "上げた。")], continuesFromPreviousPage: true)
        let project = BookProject(pages: [first, second])
        #expect(TextExporter.render(project: project, format: .aozora).contains("｜星空《ほしぞら》を見上げた。"))
        #expect(TextExporter.render(project: project, format: .markdown).contains("<ruby>星空<rt>ほしぞら</rt></ruby>を見上げた。"))
    }
    @Test func closedDialogueAtPageStartDoesNotJoinButContinuationStillDoes() {
        var first = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.jpg"), order: 0)
        first.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "前ページの途中")], continuesToNextPage: true)
        var second = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/2.jpg"), order: 1)
        for text in ["「新しい会話」", " 『別の会話』  "] {
            second.result = OCRResult(blocks: [TextBlock(type: .dialogue, text: text)], continuesFromPreviousPage: true)
            let project = BookProject(pages: [first, second])
            #expect(TextExporter.render(project: project, format: .aozora) == "前ページの途中\n" + text + "\n")
            #expect(TextExporter.render(project: project, format: .markdown) == "前ページの途中\n\n" + text + "\n")
        }
        second.result = OCRResult(blocks: [TextBlock(type: .dialogue, text: "から続く発話」")], continuesFromPreviousPage: true)
        let continued = BookProject(pages: [first, second])
        #expect(TextExporter.render(project: continued, format: .aozora) == "前ページの途中から続く発話」\n")
        #expect(TextExporter.render(project: continued, format: .markdown) == "前ページの途中から続く発話」\n")
    }
    @Test func ambiguousHeaderIsPreserved() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.jpg"), order: 0)
        page.result = OCRResult(runningHeaders: ["章題"])
        var pages = [page]
        PageReview.assess(&pages)
        #expect(pages[0].needsReview)
        #expect(pages[0].heldTexts == ["章題"])
    }
    @Test func repeatedHeaderAndPageNumbers() {
        var pages = (1...3).map { number in
            var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/\(number).jpg"), order: number)
            page.result = OCRResult(pageType: .body, pageNumber: String(number), runningHeaders: ["書名"], blocks: [TextBlock(type: .paragraph, text: "本文")])
            page.layoutRegions = [LayoutRegion(rect: CGRect(x: 0.1, y: 0.02, width: 0.2, height: 0.02), kind: "topCandidate", text: "書名"), LayoutRegion(rect: CGRect(x: 0.8, y: 0.02, width: 0.05, height: 0.02), kind: "topCandidate", text: String(number))]
            return page
        }
        PageReview.assess(&pages)
        #expect(pages.allSatisfy { $0.heldTexts.isEmpty })
        #expect(pages.allSatisfy { $0.result?.blocks.first?.text == "本文" })
    }
    @Test func repeatedEvaluationRemovesAutomaticHold() {
        var first = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.jpg"), order: 0)
        first.result = OCRResult(pageType: .body, runningHeaders: ["書名"])
        first.layoutRegions = [LayoutRegion(rect: CGRect(x: 0.1, y: 0.02, width: 0.2, height: 0.02), kind: "topCandidate", text: "書名")]
        var pages = [first]
        PageReview.assess(&pages)
        var second = first
        second.id = UUID(); second.sourceURL = URL(fileURLWithPath: "/tmp/2.jpg"); second.order = 1
        pages.append(second)
        PageReview.assess(&pages)
        #expect(pages[0].heldTexts.isEmpty)
    }
    @Test func upperCandidateIsNotMirrored() throws {
        let image = NSImage(size: NSSize(width: 400, height: 600))
        image.lockFocus(); NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 400, height: 600).fill()
        NSColor.black.setFill(); NSRect(x: 80, y: 530, width: 70, height: 12).fill(); image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let data = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let page = try #require(ImageProcessor().importPages(urls: [url]).first)
        #expect(page.layoutRegions.contains { $0.rect.minY < 0.15 })
    }
    @Test func illustrationWithTextRequiresReview() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.jpg"), order: 0)
        page.result = OCRResult(pageType: .illustration, blocks: [TextBlock(type: .paragraph, text: "幻覚")])
        var pages = [page]; PageReview.assess(&pages)
        #expect(pages[0].needsReview)
    }
    @Test func emphasisIsRendered() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.jpg"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "それは奇跡［＃「奇跡」に傍点］だった。")])
        #expect(TextExporter.render(project: BookProject(pages: [page]), format: .markdown).contains("<span style=\"text-emphasis: sesame\">奇跡</span>"))
    }
    @Test func nonlocalEndpointRejected() async {
        var settings = OCRSettings(); settings.endpoint = "http://example.com"
        await #expect(throws: LMStudioError.self) { try await LMStudioClient().checkConnection(settings: settings) }
    }
}
