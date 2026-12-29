import Foundation

/// Removes candidates only when image text and a corroborating page agree.
/// Ambiguous candidates remain in heldTexts and therefore in the export.
struct PageReview {
    private struct Evidence {
        let text: String
        let x: CGFloat
        let y: CGFloat
    }
    private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
    }
    private static func effectiveType(_ page: OCRPage) -> PageType? {
        page.pageTypeOverride ?? page.suggestedPageType ?? page.result?.pageType
    }
    private static func evidence(_ page: OCRPage, matching text: String) -> [Evidence] {
        // Stored candidate coordinates describe the original upright scan. After a
        // manual crop or rotation those coordinates may no longer describe the OCR page.
        guard !page.reviewReasons.contains("furnitureAnalysis"), page.rotation % 360 == 0, abs(page.deskewAngle) <= 0.5,
              page.crop.width > 0, page.crop.height > 0 else { return [] }
        let wanted = normalized(text)
        guard !wanted.isEmpty else { return [] }
        return page.layoutRegions.compactMap { region in
            let r = region.rect, crop = page.crop
            guard region.kind == "topCandidate", let text = region.text,
                  normalized(text) == wanted,
                  r.width > 0, r.height > 0,
                  r.minX >= crop.minX, r.maxX <= crop.maxX,
                  r.minY >= crop.minY, r.maxY <= crop.maxY,
                  (r.maxY - crop.minY) / crop.height <= 0.25,
                  r.width / crop.width <= 0.65, r.height / crop.height <= 0.08 else { return nil }
            return Evidence(text: wanted, x: (r.midX - crop.minX) / crop.width, y: (r.midY - crop.minY) / crop.height)
        }
    }
    private static func samePosition(_ a: Evidence, _ b: Evidence, mirrored: Bool = false) -> Bool {
        abs(a.y - b.y) <= 0.04 && (abs(a.x - b.x) <= 0.10 || (mirrored && abs(a.x + b.x - 1) <= 0.15))
    }
    private static func appearsInBody(_ text: String, result: OCRResult) -> Bool {
        let value = normalized(text)
        return !value.isEmpty && result.blocks.contains { normalized($0.text).contains(value) }
    }
    private static func headerIsConfirmed(_ header: String, pageIndex: Int, pages: [OCRPage], result: OCRResult) -> Bool {
        let value = normalized(header)
        guard !value.hasPrefix("「"), !value.hasPrefix("『"), value.count <= 40,
              !appearsInBody(header, result: result) else { return false }
        let current = evidence(pages[pageIndex], matching: header)
        guard !current.isEmpty else { return false }
        return pages.indices.contains { other in
            guard other != pageIndex, pages[other].id != pages[pageIndex].id,
                  pages[other].sourceURL.standardizedFileURL != pages[pageIndex].sourceURL.standardizedFileURL,
                  pages[other].status != .excluded, effectiveType(pages[other]) == .body,
                  !pages[other].restoredTexts.contains(header), !pages[other].excludedTexts.contains(header),
                  let peer = pages[other].result,
                  peer.runningHeaders.contains(where: { normalized($0) == normalized(header) }),
                  !appearsInBody(header, result: peer) else { return false }
            return current.contains { a in evidence(pages[other], matching: header).contains { samePosition(a, $0) } }
        }
    }
    private static func numberIsConfirmed(_ number: String, pageIndex: Int, pages: [OCRPage], result: OCRResult) -> Bool {
        let valueText = normalized(number)
        guard !valueText.isEmpty, valueText.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(valueText), !appearsInBody(number, result: result) else { return false }
        let current = evidence(pages[pageIndex], matching: number)
        guard !current.isEmpty else { return false }
        return pages.indices.contains { other in
            let delta = other - pageIndex
            guard delta != 0, abs(delta) <= 2, pages[other].id != pages[pageIndex].id,
                  pages[other].sourceURL.standardizedFileURL != pages[pageIndex].sourceURL.standardizedFileURL,
                  pages[other].status != .excluded, effectiveType(pages[other]) == .body,
                  let peer = pages[other].result, let peerNumber = peer.pageNumber,
                  !pages[other].restoredTexts.contains(peerNumber), !pages[other].excludedTexts.contains(peerNumber),
                  let peerValue = Int(normalized(peerNumber)), !appearsInBody(peerNumber, result: peer) else { return false }
            let (expected, overflow) = value.addingReportingOverflow(delta)
            guard !overflow, expected == peerValue else { return false }
            let peers = evidence(pages[other], matching: peerNumber)
            return current.contains { a in peers.contains { samePosition(a, $0, mirrored: abs(delta) == 1) } }
        }
    }
    static func assess(_ pages: inout [OCRPage]) {
        // Read evidence from a snapshot so updates never affect another page's decision.
        let snapshot = pages
        for index in pages.indices {
            guard let result = snapshot[index].result, snapshot[index].status != .excluded, !snapshot[index].reviewConfirmed, !snapshot[index].isProofread else { continue }
            let kind = effectiveType(snapshot[index])
            let automatic = Set(result.runningHeaders + [result.pageNumber].compactMap { $0 })
            var held = snapshot[index].heldTexts.filter { !automatic.contains($0) }
            func hold(_ text: String) {
                guard !snapshot[index].restoredTexts.contains(text), !snapshot[index].excludedTexts.contains(text), !held.contains(text) else { return }
                held.append(text)
            }
            for header in result.runningHeaders {
                if kind != .body || !headerIsConfirmed(header, pageIndex: index, pages: snapshot, result: result) { hold(header) }
            }
            if let number = result.pageNumber,
               kind != .body || !numberIsConfirmed(number, pageIndex: index, pages: snapshot, result: result) { hold(number) }
            pages[index].heldTexts = held
            pages[index].reviewReasons.removeAll { $0 == "furniture" || $0 == "boundary" || $0 == "pageType" }
            if !held.isEmpty { pages[index].reviewReasons.append("furniture") }
            if snapshot[index].pageTypeOverride == nil, kind == .cover || kind == .frontispiece {
                pages[index].reviewReasons.append("pageType")
            }
            if index > 0, let previous = snapshot[index - 1].result, previous.continuesToNextPage != result.continuesFromPreviousPage {
                pages[index].reviewReasons.append("boundary")
            }
            let modelWarning = !result.uncertainTexts.isEmpty || ((result.pageType == .blank || result.pageType == .illustration) && !result.blocks.isEmpty)
            if modelWarning && !pages[index].reviewReasons.contains("model") { pages[index].reviewReasons.append("model") }
            pages[index].needsReview = !pages[index].reviewReasons.isEmpty
        }
    }
}
