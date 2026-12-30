import Foundation
import CoreGraphics

/// Coordinates are relative to the cropped, rotated image sent to OCR (top-left origin).
struct OCRIllustration: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var beforeBlock: Int
    var description: String
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct Illustration: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var rect: CGRect
    /// A boundary in the OCR block array: zero is before the first block.
    var beforeBlock: Int
    var description: String = ""
    /// Freeze the image transform so later page adjustments do not move a saved selection.
    var sourceCrop: CGRect
    var rotation: Int
    var deskewAngle: Double

    static func make(page: OCRPage, rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), beforeBlock: Int = 0, description: String = "") -> Illustration {
        Illustration(rect: rect, beforeBlock: beforeBlock, description: description,
                     sourceCrop: page.crop, rotation: page.rotation, deskewAngle: page.deskewAngle)
    }
    var filename: String { "fig_" + id.uuidString.lowercased().replacingOccurrences(of: "-", with: "") + ".png" }
    static func valid(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy { $0.isFinite } &&
        rect.minX >= 0 && rect.minY >= 0 && rect.width > 0 && rect.height > 0 &&
        rect.maxX <= 1.000001 && rect.maxY <= 1.000001
    }
}

struct IllustrationState: Codable, Equatable, Sendable {
    /// A manual removal is also a decision; an empty manual collection must survive re-OCR.
    var isManual: Bool = false
    var items: [Illustration] = []
}

extension OCRPage {
    var illustrations: [Illustration] { illustrationState?.items ?? [] }
    var orderedIllustrations: [Illustration] {
        illustrations.enumerated().sorted {
            if $0.element.beforeBlock != $1.element.beforeBlock { return $0.element.beforeBlock < $1.element.beforeBlock }
            return $0.offset < $1.offset
        }.map(\.element)
    }

    mutating func registerIllustrations(from response: OCRResult) {
        guard illustrationState?.isManual != true else { return }
        var candidates = response.illustrations ?? []
        // Older servers can still identify a full-page illustration without coordinates.
        if candidates.isEmpty && response.pageType == .illustration && response.blocks.isEmpty {
            candidates = [OCRIllustration(x: 0, y: 0, width: 1, height: 1, beforeBlock: 0, description: "")]
        }
        var items: [Illustration] = []
        for candidate in candidates where Illustration.valid(candidate.rect) && candidate.beforeBlock >= 0 && candidate.beforeBlock <= response.blocks.count {
            guard !items.contains(where: { $0.rect == candidate.rect }) else { continue }
            var item = Illustration.make(page: self, rect: candidate.rect, beforeBlock: candidate.beforeBlock, description: candidate.description)
            if let old = illustrations.first(where: { $0.rect == item.rect && $0.sourceCrop == crop && $0.rotation == rotation && $0.deskewAngle == deskewAngle }) { item.id = old.id }
            items.append(item)
        }
        illustrationState = IllustrationState(items: items)
        reviewReasons.removeAll { $0 == "illustration" }
        if !items.isEmpty || candidates.count != items.count {
            reviewReasons.append("illustration")
            reviewConfirmed = false
            needsReview = true
        }
    }
}
