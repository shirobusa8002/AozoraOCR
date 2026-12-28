import Foundation
import ImageIO
import Vision

/// Estimates slight scan skew from Vision's text rectangle edges. Returns nil when evidence is weak.
struct SkewEstimator {
    static func estimate(url: URL) throws -> Double? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { throw ImageProcessingError.invalidImage }
        let request = VNDetectTextRectanglesRequest()
        request.reportCharacterBoxes = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let angles = (request.results ?? []).compactMap { observation -> Double? in
            let deltaX = observation.topRight.x - observation.topLeft.x
            let deltaY = observation.topRight.y - observation.topLeft.y
            guard deltaX > 0.01 else { return nil }
            let angle = atan2(Double(deltaY), Double(deltaX)) * 180 / .pi
            return abs(angle) <= 5 ? angle : nil
        }.sorted()
        guard angles.count >= 3 else { return nil }
        let median = angles[angles.count / 2]
        guard angles.filter({ abs($0 - median) < 1 }).count * 2 >= angles.count else { return nil }
        return median
    }
}
