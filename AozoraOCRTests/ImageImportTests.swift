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
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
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
}
