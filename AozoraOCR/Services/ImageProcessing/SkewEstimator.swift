import Foundation
import ImageIO

/// Estimates a clockwise correction using vertical-ink projection. Returns nil when evidence is weak.
struct SkewEstimator {
    static func estimate(url: URL) throws -> Double? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 600] as CFDictionary) else { throw ImageProcessingError.invalidImage }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var points: [(Double, Double)] = []
        for y in stride(from: height / 5, to: height * 9 / 10, by: 2) {
            for x in stride(from: width / 10, to: width * 9 / 10, by: 2) where pixels[y * width + x] < 130 { points.append((Double(x), Double(y))) }
        }
        guard points.count > 200 else { return nil }
        var scores: [(Double, Double)] = []
        for step in -16...16 {
            let angle = Double(step) * 0.25
            let slope = tan(angle * .pi / 180)
            var bins = [Int](repeating: 0, count: width + height / 5 + 4)
            for (x, y) in points {
                let index = (Int(x + slope * (y - Double(height) / 2)) + height / 10) / 3
                if bins.indices.contains(index) { bins[index] += 1 }
            }
            scores.append((angle, bins.reduce(0.0) { $0 + Double($1 * $1) }))
        }
        guard let best = scores.max(by: { $0.1 < $1.1 }), let zero = scores.first(where: { $0.0 == 0 }), best.1 > zero.1 * 1.02, abs(best.0) < 4 else { return nil }
        return -best.0
    }
}
