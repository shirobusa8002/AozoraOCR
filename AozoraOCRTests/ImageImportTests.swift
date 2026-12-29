import AppKit
import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import AozoraOCR

struct ImageImportTests {
    private func writeImage(_ url: URL, wide: Bool) throws {
        let width = wide ? 600 : 300, height = 400
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        if wide { for x in [70, 100, 130, 400, 430, 460] { context.fill(CGRect(x: x, y: 60, width: 10, height: 250)) } }
        let image = try #require(context.makeImage())
        let type = url.pathExtension.lowercased() == "png" ? "public.png" : "public.jpeg"
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); #expect(CGImageDestinationFinalize(destination))
    }
    @Test func naturalOrderAndMixedSpread() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["10", "1", "2"] { try writeImage(directory.appendingPathComponent("\(name).jpg"), wide: name == "2") }
        let pages = try ImageProcessor().importPages(urls: [directory])
        #expect(pages.map(\.sourceURL.lastPathComponent) == ["1.jpg", "2.jpg", "2.jpg", "10.jpg"])
        #expect(pages.map(\.side) == [.single, .right, .left, .single])
    }
    @Test func pngAndJpegMixedFolderAndIndividualInput() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = directory.appendingPathComponent("2.PNG")
        let jpeg = directory.appendingPathComponent("10.jpg")
        let pngSpread = directory.appendingPathComponent("1.png")
        try writeImage(png, wide: false)
        try writeImage(jpeg, wide: false)
        try writeImage(pngSpread, wide: true)
        try Data("ignored".utf8).write(to: directory.appendingPathComponent("3.txt"))
        let folderPages = try ImageProcessor().importPages(urls: [directory])
        #expect(folderPages.map(\.sourceURL.lastPathComponent) == ["1.png", "1.png", "2.PNG", "10.jpg"])
        #expect(folderPages.map(\.side) == [.right, .left, .single, .single])
        let individual = try ImageProcessor().importPages(urls: [jpeg, png])
        #expect(individual.map(\.sourceURL.lastPathComponent) == ["2.PNG", "10.jpg"])
        let page = try #require(individual.first)
        let prepared = try ImageProcessor().prepareImage(page: page, settings: OCRSettings())
        let preparedSource = try #require(CGImageSourceCreateWithData(prepared as CFData, nil))
        #expect(CGImageSourceGetType(preparedSource) as String? == "public.jpeg")
        #expect(NSImage(contentsOf: png) != nil)
        let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        #expect(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 80] as CFDictionary) != nil)
    }

    @Test func preparedCGImageUsesSameCroppingRotationAndJPEGEncoding() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeImage(url, wide: true)
        let processor = ImageProcessor()
        var page = OCRPage(sourceURL: url, order: 0)
        var settings = OCRSettings(); settings.maxImageDimension = 300
        for (crop, rotation, skew) in [(CGRect(x: 0, y: 0, width: 1, height: 1), 0, 0.0), (CGRect(x: 0.5, y: 0, width: 0.5, height: 1), 90, 0.0), (CGRect(x: 0, y: 0.1, width: 0.8, height: 0.8), 0, 1.5)] {
            page.crop = crop; page.rotation = rotation; page.deskewAngle = skew
            let prepared = try processor.prepareCGImage(page: page, settings: settings)
            let expected = try #require(NSBitmapImageRep(cgImage: prepared).representation(using: .jpeg, properties: [.compressionFactor: 0.9]))
            #expect(try processor.prepareImage(page: page, settings: settings) == expected)
        }
    }

}
