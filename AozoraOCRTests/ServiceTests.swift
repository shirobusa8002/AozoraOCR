import Testing
import Foundation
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
            page.result = OCRResult(pageNumber: String(number), runningHeaders: ["書名"], blocks: [TextBlock(type: .paragraph, text: "本文")])
            page.layoutRegions = [LayoutRegion(rect: CGRect(x: 0.1, y: 0.02, width: 0.2, height: 0.02), kind: "topCandidate")]
            return page
        }
        PageReview.assess(&pages)
        #expect(pages.allSatisfy { $0.heldTexts.isEmpty })
        #expect(pages.allSatisfy { $0.result?.blocks.first?.text == "本文" })
    }
    @Test func repeatedEvaluationRemovesAutomaticHold() {
        var first = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.jpg"), order: 0)
        first.result = OCRResult(runningHeaders: ["書名"])
        first.layoutRegions = [LayoutRegion(rect: CGRect(x: 0.1, y: 0.02, width: 0.2, height: 0.02), kind: "topCandidate")]
        var pages = [first]
        PageReview.assess(&pages)
        pages.append(first)
        PageReview.assess(&pages)
        #expect(pages[0].heldTexts.isEmpty)
    }
    @Test func nonlocalEndpointRejected() async {
        var settings = OCRSettings(); settings.endpoint = "http://example.com"
        await #expect(throws: LMStudioError.self) { try await LMStudioClient().checkConnection(settings: settings) }
    }
}
