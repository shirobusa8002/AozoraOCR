#if DEBUG
import Foundation

/// In-memory synthetic pages are installed only for an explicitly launched UI test.
@MainActor
enum ReviewUITestFixture {
    static func install(on model: ProjectViewModel) {
        var pages = (0..<28).map { index in
            var page = OCRPage(sourceURL: URL(fileURLWithPath: "/nonexistent/ui-test-\(String(format: "%02d", index)).png"), order: index)
            page.status = .completed
            page.result = OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "テスト本文")])
            return page
        }
        pages[1].needsReview = true; pages[1].reviewReasons = ["paragraph", "boundary"]
        pages[22].needsReview = true; pages[22].reviewReasons = ["furniture", "response"]
        model.project = BookProject(pages: pages)
        model.selectedID = pages[1].id
    }
}
#endif
