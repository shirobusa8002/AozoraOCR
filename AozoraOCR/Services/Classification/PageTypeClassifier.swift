import CoreGraphics
import Foundation
import ImageIO

/// Conservative visual hints for front matter. A hint never excludes text or a page.
struct PageTypeClassifier: Sendable {
    static func classifyImported(_ pages: [OCRPage], startingIndex: Int = 0) -> [OCRPage] {
        var imported = pages
        var positions: [URL: Int] = [:]
        var suggestions: [URL: PageType] = [:]
        for i in imported.indices {
            let url = imported[i].sourceURL
            if positions[url] == nil {
                let sourceIndex = startingIndex + positions.count
                positions[url] = sourceIndex
                suggestions[url] = suggest(url: url, sourceIndex: sourceIndex)
            }
            if let suggestion = suggestions[url] {
                imported[i].suggestedPageType = suggestion
                if !imported[i].reviewReasons.contains("pageType") { imported[i].reviewReasons.append("pageType") }
                imported[i].needsReview = true
            }
        }
        return imported
    }
    static func suggest(url: URL, sourceIndex: Int) -> PageType? {
        guard (0..<12).contains(sourceIndex) else { return nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 128] as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        guard let context = CGContext(data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var nonwhite = 0, colored = 0
        for pixel in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[pixel]), g = Int(rgba[pixel + 1]), b = Int(rgba[pixel + 2])
            if min(r, g, b) < 235 { nonwhite += 1; if max(r, g, b) - min(r, g, b) > 28 { colored += 1 } }
        }
        guard nonwhite > width * height / 12, colored * 5 > nonwhite else { return nil }
        let aspect = Double(width) / Double(height)
        if aspect < 1.3 && (sourceIndex == 0 || (sourceIndex < 4 && aspect >= 1)) { return .cover }
        return .frontispiece
    }
}
