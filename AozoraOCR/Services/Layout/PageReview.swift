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
            let candidates = pages[index].layoutRegions.filter { $0.kind == "topCandidate" }
            let ambiguous = result.runningHeaders.filter { header in
                guard counts[header, default: 0] >= 2, !candidates.isEmpty else { return true }
                return !pages.indices.contains { other in
                    guard other != index, pages[other].result?.runningHeaders.contains(header) == true else { return false }
                    return candidates.contains { candidate in
                        pages[other].layoutRegions.contains { region in
                            let currentCrop = pages[index].crop
                            let otherCrop = pages[other].crop
                            guard currentCrop.width > 0, currentCrop.height > 0, otherCrop.width > 0, otherCrop.height > 0 else { return false }
                            let currentX = (candidate.rect.midX - currentCrop.minX) / currentCrop.width
                            let currentY = (candidate.rect.midY - currentCrop.minY) / currentCrop.height
                            let otherX = (region.rect.midX - otherCrop.minX) / otherCrop.width
                            let otherY = (region.rect.midY - otherCrop.minY) / otherCrop.height
                            return region.kind == "topCandidate" && abs(otherX - currentX) < 0.12 && abs(otherY - currentY) < 0.05
                        }
                    }
                }
            }
            let candidatesForAutomaticReview = Set(result.runningHeaders + [result.pageNumber].compactMap { $0 })
            var held = pages[index].heldTexts.filter { !candidatesForAutomaticReview.contains($0) }
            held.append(contentsOf: ambiguous.filter { !held.contains($0) })
            if let number = result.pageNumber, let value = Int(number) {
                let previous = index > 0 ? pages[index - 1].result?.pageNumber.flatMap(Int.init) : nil
                let next = index + 1 < pages.count ? pages[index + 1].result?.pageNumber.flatMap(Int.init) : nil
                let follows = previous.map { $0 < Int.max && $0 + 1 == value } ?? false
                let precedes = next.map { value < Int.max && value + 1 == $0 } ?? false
                if !follows && !precedes { held.append(number) }
            } else if let number = result.pageNumber { held.append(number) }
            pages[index].heldTexts = held
            pages[index].reviewReasons.removeAll { $0 == "furniture" || $0 == "boundary" }
            if !held.isEmpty { pages[index].reviewReasons.append("furniture") }
            if index > 0, let previous = pages[index - 1].result, previous.continuesToNextPage != result.continuesFromPreviousPage {
                pages[index].reviewReasons.append("boundary")
            }
            let modelWarning = !result.uncertainTexts.isEmpty || ((result.pageType == .blank || result.pageType == .illustration) && !result.blocks.isEmpty)
            if modelWarning && !pages[index].reviewReasons.contains("model") { pages[index].reviewReasons.append("model") }
            pages[index].needsReview = !pages[index].reviewConfirmed && !pages[index].reviewReasons.isEmpty
        }
    }
}
