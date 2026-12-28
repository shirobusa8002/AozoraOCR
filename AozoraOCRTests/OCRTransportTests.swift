import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import AozoraOCR

private actor Attempts {
    var count = 0
    func reply(_ request: URLRequest) throws -> Data {
        count += 1
        return try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "invalid json \(count)"], "finish_reason": "stop"]]])
    }
}
struct OCRTransportTests {
    @Test func invalidJSONRetriesAndPreservesLastRawResponse() async throws {
        let width = 20, height = 30
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); #expect(CGImageDestinationFinalize(destination))
        let attempts = Attempts()
        let client = LMStudioClient(transport: { request in try await attempts.reply(request) })
        let response = try await client.recognize(page: OCRPage(sourceURL: url, order: 0), settings: OCRSettings())
        #expect(response.result == nil)
        #expect(response.needsReview)
        #expect(response.rawResponse == "invalid json 3")
        #expect(await attempts.count == 3)
    }
}
