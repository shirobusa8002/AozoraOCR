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
            var held = ambiguous
            if let number = result.pageNumber, let value = Int(number) {
                let previous = index > 0 ? pages[index - 1].result?.pageNumber.flatMap(Int.init) : nil
                let next = index + 1 < pages.count ? pages[index + 1].result?.pageNumber.flatMap(Int.init) : nil
                if previous != value - 1 && next != value + 1 { held.append(number) }
            } else if let number = result.pageNumber { held.append(number) }
            pages[index].heldTexts = held
            if !held.isEmpty { pages[index].needsReview = true }
            if index > 0, let previous = pages[index - 1].result, previous.continuesToNextPage != result.continuesFromPreviousPage {
                pages[index - 1].needsReview = true; pages[index].needsReview = true
            }
        }
    }
}
