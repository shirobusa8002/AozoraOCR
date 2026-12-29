import Foundation
import Testing
@testable import AozoraOCR

@MainActor
struct ParagraphIntegrationTests {
    private func package(_ pages: [OCRPage]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        try ProjectStore(url: url, create: true).save(BookProject(pages: pages))
        return url
    }
    nonisolated private static func mark(_ page: OCRPage) throws -> ParagraphReconstruction {
        var result = page.result!
        result.blocks[0].text = "　" + result.blocks[0].text
        return ParagraphReconstruction(result: result, changed: true, needsReview: true, diagnostics: [])
    }
    @Test func newOCRAutomaticallyReconstructsAndPreservesRawResponse() async throws {
        let page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/input.png"), order: 0)
        let url = try package([page]); defer { try? FileManager.default.removeItem(at: url) }
        let model = ProjectViewModel(reconstruct: Self.mark, recognize: { _, _ in
            OCRResponse(result: OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "｜星《ほし》")]), rawResponse: "生応答", needsReview: false)
        })
        model.open(url); model.start()
        while model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages[0].result?.blocks[0].text == "　｜星《ほし》")
        #expect(model.project.pages[0].rawResponse == "生応答")
        #expect(model.project.pages[0].needsReview)
        #expect(model.project.pages[0].reviewReasons.contains("paragraph"))
    }
    @Test func existingResultsProtectCorrectionsAndFailureKeepsOriginal() async throws {
        var pages = (0..<4).map { OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/\($0).png"), order: $0) }
        for i in pages.indices { pages[i].result = OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "本文")]); pages[i].rawResponse = "生\(i)"; pages[i].status = .completed }
        pages[1].isProofread = true; pages[2].reviewConfirmed = true
        let url = try package(pages); defer { try? FileManager.default.removeItem(at: url) }
        let model = ProjectViewModel(reconstruct: { page in
            if page.order == 3 { throw CocoaError(.fileNoSuchFile) }
            return try Self.mark(page)
        })
        model.open(url); model.reconstructExisting(selectedOnly: false)
        while model.isReconstructing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages.map { $0.result!.blocks[0].text } == ["　本文", "本文", "本文", "本文"])
        #expect(model.project.pages.map(\.rawResponse) == ["生0", "生1", "生2", "生3"])
        #expect(model.project.pages[3].needsReview)
        #expect(model.project.pages[3].reviewReasons.contains("paragraph"))
        #expect(try ProjectStore(url: url).load(BookProject.self).pages[0].result?.blocks[0].text == "　本文")
    }
    @Test func manualReapplyKeepsExistingParagraphReview() async throws {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/input.png"), order: 0)
        page.status = .completed
        page.result = OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "続き")], continuesFromPreviousPage: true)
        page.reviewReasons = ["paragraph"]; page.needsReview = true; page.rawResponse = "元の応答"
        let url = try package([page]); defer { try? FileManager.default.removeItem(at: url) }
        let model = ProjectViewModel(reconstruct: { page in
            ParagraphReconstruction(result: page.result!, changed: false, needsReview: false, diagnostics: [])
        })
        model.open(url); model.reconstructExisting(selectedOnly: true)
        while model.isReconstructing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages[0].reviewReasons.contains("paragraph"))
        #expect(model.project.pages[0].needsReview)
        #expect(model.project.pages[0].rawResponse == "元の応答")
        let saved = try ProjectStore(url: url).load(BookProject.self)
        #expect(saved.pages[0].needsReview)
        #expect(saved.pages[0].reviewReasons.contains("paragraph"))
    }

}
