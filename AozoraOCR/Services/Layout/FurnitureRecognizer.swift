import Foundation
import CoreGraphics
import Vision

/// Associates model furniture candidates with text independently read from small,
/// isolated upper-margin image regions. This never edits the page or its source.
struct FurnitureRecognizer: Sendable {
    func recognize(page: OCRPage) throws -> [LayoutRegion] {
        var regions = page.layoutRegions
        guard let result = page.result, !result.runningHeaders.isEmpty || result.pageNumber != nil,
              (page.pageTypeOverride ?? page.suggestedPageType ?? result.pageType) == .body,
              page.rotation % 360 == 0, abs(page.deskewAngle) < 0.05,
              page.crop.width > 0, page.crop.height > 0 else {
            for index in regions.indices where regions[index].kind == "topCandidate" { regions[index].text = nil }
            return regions
        }
        let indices = regions.indices.filter { index in
            let region = regions[index], rect = region.rect, crop = page.crop
            return region.kind == "topCandidate" && rect.width > 0 && rect.height > 0 &&
                rect.minX >= crop.minX && rect.maxX <= crop.maxX && rect.minY >= crop.minY && rect.maxY <= crop.maxY &&
                (rect.maxY - crop.minY) / crop.height <= 0.25 && rect.width / crop.width <= 0.65 && rect.height / crop.height <= 0.08
        }
        guard !indices.isEmpty, indices.count <= 12 else { return regions.map { region in var value = region; if value.kind == "topCandidate" { value.text = nil }; return value } }
        var fullPage = page
        fullPage.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        fullPage.rotation = 0; fullPage.deskewAngle = 0
        var settings = OCRSettings(); settings.maxImageDimension = 2560
        let image = try ImageProcessor().prepareCGImage(page: fullPage, settings: settings)
        let imageRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        for index in regions.indices where regions[index].kind == "topCandidate" { regions[index].text = nil }
        for index in indices {
            let r = regions[index].rect
            let rect = CGRect(x: r.minX * CGFloat(image.width), y: r.minY * CGFloat(image.height), width: r.width * CGFloat(image.width), height: r.height * CGFloat(image.height))
            let padding = max(3, min(12, rect.height * 0.25))
            let expanded = rect.insetBy(dx: -padding, dy: -padding).intersection(imageRect).integral
            guard let crop = image.cropping(to: expanded) else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["ja-JP", "en-US"]
            try VNImageRequestHandler(cgImage: crop).perform([request])
            let observations = request.results ?? []
            let candidates = observations.compactMap { $0.topCandidates(1).first }
            guard !candidates.isEmpty, candidates.allSatisfy({ $0.confidence >= 0.65 }) else { continue }
            let text = candidates.map(\.string).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { regions[index].text = text }
        }
        return regions
    }
}
