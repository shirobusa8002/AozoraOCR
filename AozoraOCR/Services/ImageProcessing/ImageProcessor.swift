import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ImageProcessingError: LocalizedError {
    case invalidImage, invalidCrop
    var errorDescription: String? { switch self { case .invalidImage: "JPEG画像を読み込めません。"; case .invalidCrop: "画像の切り抜き範囲が不正です。" } }
}
struct ImageProcessor: Sendable {
    func importPages(urls: [URL]) throws -> [OCRPage] {
        var files: [URL] = []
        for url in urls {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue {
                files += (try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)).filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            } else if ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) { files.append(url) }
        }
        files.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var pages: [OCRPage] = []
        for url in files {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw ImageProcessingError.invalidImage }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            func page(_ side: PageSide, _ crop: CGRect, review: Bool = false) -> OCRPage {
                var p = OCRPage(sourceURL: url, order: pages.count, side: side, crop: crop)
                p.needsReview = review; p.bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                p.fileSize = values?.fileSize.map(Int64.init); p.modificationDate = values?.contentModificationDate
                return p
            }
            // A wide image may be an illustration. Keep it intact until reviewed.
            if Double(width) / Double(height) > 1.25 {
                pages.append(page(.single, CGRect(x: 0, y: 0, width: 1, height: 1), review: true))
            } else { pages.append(page(.single, CGRect(x: 0, y: 0, width: 1, height: 1))) }
        }
        return pages
    }
    func prepareImage(page: OCRPage, settings: OCRSettings) throws -> Data {
        let accessed = page.sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { page.sourceURL.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(page.sourceURL as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(1, settings.maxImageDimension)] as CFDictionary) else { throw ImageProcessingError.invalidImage }
        let c = page.crop.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !c.isNull, c.width > 0, c.height > 0, let cropped = image.cropping(to: CGRect(x: c.minX * CGFloat(image.width), y: c.minY * CGFloat(image.height), width: c.width * CGFloat(image.width), height: c.height * CGFloat(image.height)).integral) else { throw ImageProcessingError.invalidCrop }
        let bitmap = NSBitmapImageRep(cgImage: cropped)
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { throw ImageProcessingError.invalidImage }
        return data
    }
}
