import Foundation
import Testing
@testable import AozoraOCR

@MainActor
struct ReviewNavigationTests {
    private func page(_ number: Int, status: PageStatus = .completed, review: Bool = true) -> OCRPage {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/review-\(number).jpg"), order: number)
        page.status = status; page.needsReview = review
        if status == .completed { page.result = OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "本文\(number)")]) }
        return page
    }
    @Test func nextAndPreviousWrapAndIgnoreCurrentExcludedAndConfirmed() {
        let model = ProjectViewModel()
        var confirmed = page(3); confirmed.reviewConfirmed = true
        let pages = [page(0, review: false), page(1), page(2, status: .excluded), confirmed, page(4), page(5, status: .failed)]
        model.project.pages = pages; model.selectedID = pages[4].id
        #expect(model.reviewCount == 3)
        model.navigateReview(.next); #expect(model.selectedID == pages[5].id)
        model.navigateReview(.next); #expect(model.selectedID == pages[1].id)
        model.navigateReview(.previous); #expect(model.selectedID == pages[5].id)
        model.selectedID = nil
        model.navigateReview(.previous); #expect(model.selectedID == pages[5].id)
        model.filter = .review
        #expect(model.filteredPages.map(\.id) == [pages[1].id, pages[4].id, pages[5].id])
    }
    @Test func navigationOnlyClearsFilterWhenDestinationHidden() {
        let model = ProjectViewModel()
        let pages = [page(0), page(1), page(2, status: .pending)]
        model.project.pages = pages; model.filter = .completed; model.selectedID = pages[0].id
        model.navigateReview(.next)
        #expect(model.selectedID == pages[1].id); #expect(model.filter == .completed)
        model.navigateReview(.next)
        #expect(model.selectedID == pages[2].id); #expect(model.filter == .all)
    }
    @Test func oneTargetAndBusyPreventNavigationAndMutation() {
        let model = ProjectViewModel(); let target = page(0)
        model.project.pages = [target]; model.selectedID = target.id
        #expect(!model.canNavigateReview(.next)); #expect(!model.canNavigateReview(.previous))
        model.isRunning = true
        #expect(!model.canConfirmSelected); #expect(!model.canNavigateReview(.next))
        model.confirmSelected(); model.navigateReview(.next)
        #expect(model.selectedID == target.id); #expect(!model.project.pages[0].reviewConfirmed)
        model.isRunning = false; model.selectedID = nil
        #expect(model.canNavigateReview(.next)); model.navigateReview(.next)
        #expect(model.selectedID == target.id)
    }
    @Test func confirmRequiresCompletedResultWithoutResponseFailure() {
        let model = ProjectViewModel()
        var missing = page(1); missing.result = nil
        var stale = page(2); stale.reviewReasons = ["response"]
        var confirmed = page(3); confirmed.reviewConfirmed = true
        let invalid = [page(0, status: .pending), missing, stale, confirmed, page(4, status: .failed), page(5, status: .excluded)]
        model.project.pages = invalid
        for item in invalid {
            model.selectedID = item.id
            #expect(!model.canConfirmSelected)
            let before = model.project
            model.confirmSelected()
            #expect(model.project == before)
        }
    }
    @Test func completedProofreadPageCanBeConfirmedWithoutWarning() {
        let model = ProjectViewModel()
        var normal = page(0, review: false); normal.isProofread = true
        model.project.pages = [normal]; model.selectedID = normal.id
        #expect(model.canConfirmSelected)
        model.confirmSelected()
        #expect(model.project.pages[0].reviewConfirmed)
        #expect(model.project.pages[0].result == normal.result)
        #expect(model.project.pages[0].isProofread)
        #expect(model.project.pages[0].reviewReasons == normal.reviewReasons)
    }
    @Test func confirmInReviewFilterSelectsNextAndPreservesData() {
        let model = ProjectViewModel()
        var first = page(0); first.isProofread = true; first.reviewReasons = ["paragraph", "model"]
        let second = page(1, status: .failed)
        model.project.pages = [first, second]; model.filter = .review; model.selectedID = first.id
        #expect(model.canConfirmSelected)
        model.confirmSelected()
        #expect(model.selectedID == second.id)
        #expect(model.project.pages[0].reviewConfirmed && !model.project.pages[0].needsReview)
        #expect(model.project.pages[0].result == first.result)
        #expect(model.project.pages[0].isProofread == first.isProofread)
        #expect(model.project.pages[0].reviewReasons == first.reviewReasons)
        #expect(model.filteredPages.map(\.id) == [second.id])
    }
    @Test func confirmLastReviewClearsSelectionButAllFilterKeepsIt() {
        let model = ProjectViewModel(); let first = page(0)
        model.project.pages = [first]; model.selectedID = first.id; model.filter = .review
        model.confirmSelected(); #expect(model.selectedID == nil)
        var next = page(1); next.reviewReasons = ["image"]
        model.project.pages = [next]; model.selectedID = next.id; model.filter = .all
        model.confirmSelected(); #expect(model.selectedID == next.id)
    }
    @Test func reviewMessagesCoverReasonsAndFallbackWithoutDuplicates() {
        var target = page(0)
        target.reviewReasons = ["image", "pageType", "furniture", "manualFurniture", "furnitureAnalysis", "boundary", "model", "response", "paragraph", "unknown", "unknown"]
        let messages = target.reviewMessages
        #expect(messages.count == 9)
        #expect(Set(messages).count == messages.count)
        #expect(messages.contains { $0.contains("再OCR") })
        #expect(messages.contains { $0.contains("柱") })
        target.reviewReasons = []
        #expect(target.reviewMessages.count == 1)
        target.reviewConfirmed = true
        #expect(target.reviewMessages.isEmpty)
        #expect(!target.isReviewTarget)
    }
    @Test func confirmedStatePersistsWithoutChangingTextOrReasons() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: url) }
        var original = page(0); original.reviewReasons = ["paragraph"]; original.isProofread = true
        try ProjectStore(url: url, create: true).save(BookProject(pages: [original]))
        let model = ProjectViewModel(); model.open(url); model.confirmSelected(); model.flush()
        let saved = try ProjectStore(url: url).load(BookProject.self)
        #expect(saved.pages[0].reviewConfirmed)
        #expect(!saved.pages[0].needsReview)
        #expect(saved.pages[0].result == original.result)
        #expect(saved.pages[0].reviewReasons == original.reviewReasons)
        #expect(saved.pages[0].isProofread)
    }
}
