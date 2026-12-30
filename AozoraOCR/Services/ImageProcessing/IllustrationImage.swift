import AppKit
import Foundation

struct IllustrationImage {
    static func render(page: OCRPage, item: Illustration, maxDimension: Int = 65536) throws -> CGImage {
        guard Illustration.valid(item.rect) else { throw ImageProcessingError.invalidCrop }
        var source = page
        source.crop = item.sourceCrop
        source.rotation = item.rotation
        source.deskewAngle = item.deskewAngle
        var settings = OCRSettings()
        settings.maxImageDimension = maxDimension
        let image = try ImageProcessor().prepareCGImage(page: source, settings: settings)
        let rect = CGRect(x: item.rect.minX * CGFloat(image.width), y: item.rect.minY * CGFloat(image.height),
                          width: item.rect.width * CGFloat(image.width), height: item.rect.height * CGFloat(image.height)).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: rect) else { throw ImageProcessingError.invalidCrop }
        return cropped
    }
    static func png(page: OCRPage, item: Illustration, maxDimension: Int = 65536) throws -> (data: Data, size: CGSize) {
        let image = try render(page: page, item: item, maxDimension: maxDimension)
        guard let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw ImageProcessingError.invalidImage }
        return (bytes, CGSize(width: image.width, height: image.height))
    }
}
