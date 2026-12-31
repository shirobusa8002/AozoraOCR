import Foundation
import AppKit
import ImageIO
import CoreImage
import UniformTypeIdentifiers

enum ImageProcessingError: LocalizedError {
    case invalidImage, invalidCrop
    var errorDescription: String? { switch self { case .invalidImage: "画像を読み込めません。"; case .invalidCrop: "画像の切り抜き範囲が不正です。" } }
}
enum PreparationStage: String, CaseIterable {
    case metadata, loadAndResize, cropAndRotate, jpeg, base64, assemble
}

struct ImageProcessor: Sendable {
    private static let imageContext = CIContext(options: [.useSoftwareRenderer: true])
    func importPages(urls: [URL]) throws -> [OCRPage] {
        var files: [URL] = []
        for url in urls {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue {
                files += (try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)).filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
            } else if ["jpg", "jpeg", "png"].contains(url.pathExtension.lowercased()) { files.append(url) }
        }
        files.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var pages: [OCRPage] = []
        for url in files {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw ImageProcessingError.invalidImage }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
            let orientedWidth = (5...8).contains(orientation) ? height : width
            let orientedHeight = (5...8).contains(orientation) ? width : height
            let regions = Self.topRegions(source)
            let detectedSkew = (try? SkewEstimator.estimate(url: url)) ?? 0
            func page(_ side: PageSide, _ crop: CGRect, review: Bool = false) -> OCRPage {
                var p = OCRPage(sourceURL: url, order: pages.count, side: side, crop: crop)
                p.needsReview = review; if review { p.reviewReasons.append("image") }; p.bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                p.fileSize = values?.fileSize.map(Int64.init); p.modificationDate = values?.contentModificationDate
                p.layoutRegions = regions.compactMap { region in
                    let intersection = region.rect.intersection(crop)
                    guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { return nil }
                    // An upper candidate cut by the gutter cannot safely be linked to text.
                    if region.kind == "topCandidate" {
                        let tolerance: CGFloat = 1e-9
                        guard region.rect.minX >= crop.minX - tolerance, region.rect.maxX <= crop.maxX + tolerance,
                              region.rect.minY >= crop.minY - tolerance, region.rect.maxY <= crop.maxY + tolerance else { return nil }
                    }
                    return LayoutRegion(rect: intersection, kind: region.kind, needsReview: region.needsReview)
                }
                p.deskewAngle = detectedSkew
                return p
            }
            // Split only when a clear central gutter separates ink on both sides.
            if Double(orientedWidth) / Double(orientedHeight) > 1.25, let split = Self.detectGutter(source) {
                pages.append(page(.right, CGRect(x: split, y: 0, width: 1 - split, height: 1)))
                pages.append(page(.left, CGRect(x: 0, y: 0, width: split, height: 1)))
            } else { pages.append(page(.single, CGRect(x: 0, y: 0, width: 1, height: 1), review: Double(orientedWidth) / Double(orientedHeight) > 1.25)) }
        }
        return pages
    }
    /// Rebuild automatically derived source-coordinate regions for older projects.
    /// Custom regions remain intact; no existing OCR text is trusted after a refresh.
    func refreshLayoutRegions(page: OCRPage) throws -> [LayoutRegion] {
        var stale = false
        let resolved = page.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) } ?? page.sourceURL
        let access = resolved.startAccessingSecurityScopedResource()
        defer { if access { resolved.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(resolved as CFURL, nil), CGImageSourceGetCount(source) > 0 else { throw ImageProcessingError.invalidImage }
        let automatic = Self.topRegions(source).compactMap { region -> LayoutRegion? in
            let intersection = region.rect.intersection(page.crop)
            guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { return nil }
            if region.kind == "topCandidate" {
                let epsilon: CGFloat = 1e-9
                guard region.rect.minX >= page.crop.minX - epsilon, region.rect.maxX <= page.crop.maxX + epsilon,
                      region.rect.minY >= page.crop.minY - epsilon, region.rect.maxY <= page.crop.maxY + epsilon else { return nil }
            }
            return LayoutRegion(rect: intersection, kind: region.kind, needsReview: region.needsReview)
        }
        return page.layoutRegions.filter { $0.kind != "topCandidate" && $0.kind != "bodyCandidate" } + automatic
    }
    private static func topRegions(_ source: CGImageSource) -> [LayoutRegion] {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 400] as CFDictionary) else { return [] }
        let w = image.width, h = image.height
        guard w > 20, h > 20 else { return [] }
        var pixels = [UInt8](repeating: 255, count: w * h)
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The first bitmap row corresponds to the top of the drawn CGImage.
        let rows = (0..<(h / 4)).map { y in (0..<w).reduce(0) { $0 + (pixels[y * w + $1] < 180 ? 1 : 0) } }
        var regions: [LayoutRegion] = []
        var start: Int? = nil
        for y in 0..<rows.count {
            if rows[y] > 1, start == nil { start = y }
            if rows[y] <= 1, let top = start {
                let end = y
                if end - top >= 2, y + 4 < rows.count, rows[y..<min(y + 4, rows.count)].allSatisfy({ $0 <= 1 }) {
                    // A page number and a title can share the same horizontal band.
                    // Separate distant ink groups instead of attributing both to one box.
                    let inkByX = (0..<w).map { x in (top..<end).reduce(0) { $0 + (pixels[$1 * w + x] < 180 ? 1 : 0) } }
                    let activeX = inkByX.indices.filter { inkByX[$0] > 0 }
                    let maxGap = max(2, w / 35)
                    if var left = activeX.first {
                        var right = left
                        func appendGroup(_ l: Int, _ r: Int) {
                            guard r > l else { return }
                            // Reject fragments belonging to a vertically continuing body column.
                            // A genuine margin label must have clear space above and below.
                            let clearance = max(4, (end - top) * 3)
                            let above = max(0, top - clearance)..<top
                            let below = end..<min(h, end + clearance)
                            let hasAdjacentInk = (Array(above) + Array(below)).contains { y in
                                (l...r).reduce(0) { $0 + (pixels[y * w + $1] < 180 ? 1 : 0) } >= 2
                            }
                            guard !hasAdjacentInk else { return }
                            regions.append(LayoutRegion(rect: CGRect(x: CGFloat(l) / CGFloat(w), y: CGFloat(top) / CGFloat(h), width: CGFloat(r - l + 1) / CGFloat(w), height: CGFloat(end - top) / CGFloat(h)), kind: "topCandidate", needsReview: true))
                        }
                        for x in activeX.dropFirst() {
                            if x - right > maxGap { appendGroup(left, right); left = x }
                            right = x
                        }
                        appendGroup(left, right)
                    }
                }
                start = nil
            }
        }
        var minX = w, maxX = 0, minY = h, maxY = 0, inkCount = 0
        for y in (h / 4)..<h {
            for x in 0..<w where pixels[y * w + x] < 180 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y); inkCount += 1
            }
        }
        if inkCount > h, minX < maxX, minY < maxY {
            regions.append(LayoutRegion(rect: CGRect(x: CGFloat(minX) / CGFloat(w), y: CGFloat(minY) / CGFloat(h), width: CGFloat(maxX - minX + 1) / CGFloat(w), height: CGFloat(maxY - minY + 1) / CGFloat(h)), kind: "bodyCandidate", needsReview: false))
        }
        return regions
    }
    private static func detectGutter(_ source: CGImageSource) -> CGFloat? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 400] as CFDictionary) else { return nil }
        let w = image.width, h = image.height
        guard w > 20, h > 20 else { return nil }
        var pixels = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let ink = (0..<w).map { x in (0..<h).reduce(0) { $0 + (pixels[$1 * w + x] < 180 ? 1 : 0) } }
        let left = ink[(w / 8)..<(w * 3 / 8)].reduce(0, +)
        let right = ink[(w * 5 / 8)..<(w * 7 / 8)].reduce(0, +)
        guard left > h, right > h else { return nil }
        let candidates = (w * 43 / 100)..<(w * 57 / 100)
        let clear = candidates.filter { ink[$0] < max(1, h / 40) }
        guard !clear.isEmpty else { return nil }
        var runs: [ClosedRange<Int>] = []
        var start = clear[0], last = clear[0]
        for x in clear.dropFirst() {
            if x != last + 1 { runs.append(start...last); start = x }
            last = x
        }
        runs.append(start...last)
        guard let best = runs.max(by: { a, b in
            let scoreA = Double(a.count) - Double(abs((a.lowerBound + a.upperBound) / 2 - w / 2)) * 0.5
            let scoreB = Double(b.count) - Double(abs((b.lowerBound + b.upperBound) / 2 - w / 2)) * 0.5
            return scoreA < scoreB
        }) else { return nil }
        return CGFloat((best.lowerBound + best.upperBound) / 2) / CGFloat(w)
    }
    func prepareCGImage(page: OCRPage, settings: OCRSettings, stage: ((PreparationStage) -> Void)? = nil) throws -> CGImage {
        try autoreleasepool {
        var stale = false
        let resolved = page.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) } ?? page.sourceURL
        let accessed = resolved.startAccessingSecurityScopedResource()
        defer { if accessed { resolved.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(resolved as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(1, settings.maxImageDimension)] as CFDictionary) else { throw ImageProcessingError.invalidImage }
        stage?(.loadAndResize)
        let c = page.crop.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !c.isNull, c.width > 0, c.height > 0, let cropped = image.cropping(to: CGRect(x: c.minX * CGFloat(image.width), y: c.minY * CGFloat(image.height), width: c.width * CGFloat(image.width), height: c.height * CGFloat(image.height)).integral) else { throw ImageProcessingError.invalidCrop }
        let degrees = Double(page.rotation) + page.deskewAngle
        let radians = -degrees * .pi / 180
        let rendered: CGImage
        if abs(degrees) < 0.001 { rendered = cropped }
        else {
            let transformed = CIImage(cgImage: cropped).transformed(by: CGAffineTransform(rotationAngle: radians))
            guard let rotated = Self.imageContext.createCGImage(transformed, from: transformed.extent.integral) else { throw ImageProcessingError.invalidImage }
            rendered = rotated
        }
        stage?(.cropAndRotate)
        return rendered
        }
    }
    func prepareImage(page: OCRPage, settings: OCRSettings, stage: ((PreparationStage) -> Void)? = nil) throws -> Data {
        try autoreleasepool {
            let bitmap = NSBitmapImageRep(cgImage: try prepareCGImage(page: page, settings: settings, stage: stage))
            guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { throw ImageProcessingError.invalidImage }
            stage?(.jpeg)
            return data
        }
    }
}
