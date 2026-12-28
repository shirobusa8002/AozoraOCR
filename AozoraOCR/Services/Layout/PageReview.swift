import Foundation

/// Conservatively identifies recurring header candidates. OCR text remains recoverable.
struct PageReview {
    static func assess(_ pages: inout [OCRPage]) {
        var counts: [String: Int] = [:]
        for page in pages {
            for header in Set(page.result?.runningHeaders ?? []) where !header.isEmpty { counts[header, default: 0] += 1 }
        }
        for index in pages.indices {
            guard let result = pages[index].result else { continue }
            let ambiguous = result.runningHeaders.filter { counts[$0, default: 0] < 2 }
            if !ambiguous.isEmpty { pages[index].needsReview = true }
            // Retain uncertain candidates in the exported body until reviewed.
            for header in ambiguous where !pages[index].restoredTexts.contains(header) { pages[index].restoredTexts.append(header) }
            if index > 0, let previous = pages[index - 1].result, previous.continuesToNextPage != result.continuesFromPreviousPage {
                pages[index - 1].needsReview = true; pages[index].needsReview = true
            }
        }
    }
}
