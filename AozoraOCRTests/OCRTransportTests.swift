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
    @Test func replayPreservesBytesAndChecksDestinationBeforeSending() async throws {
        let image = RuntimeRegressionCorpus.bundledDirectory.appendingPathComponent("vertical.jpg")
        let settings = OCRSettings()
        let payload = try OCRClient.preparePayload(page: OCRPage(sourceURL: image, order: 0), settings: settings)
        #expect(!payload.contains(10))
        let client = OCRClient(transport: { request in
            #expect(request.url?.path == "/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
            #expect(request.httpBody == payload)
            return Data("reply".utf8)
        }, bearerToken: "test")
        for _ in 0..<2 {
            let reply = try await client.sendPreparedPayload(payload, settings: settings)
            #expect(reply == Data("reply".utf8))
        }
        var remote = settings
        remote.endpoint = "http://example.com"
        do {
            _ = try await client.sendPreparedPayload(payload, settings: remote)
            Issue.record("Remote replay accepted")
        } catch OCRClientError.invalidEndpoint { }
    }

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
    @Test func payloadIsValidAndEmbedsPreparedJPEG() async throws {
        let width = 32, height = 48
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); #expect(CGImageDestinationFinalize(destination))
        let page = OCRPage(sourceURL: url, order: 0)
        let expected = try ImageProcessor().prepareImage(page: page, settings: OCRSettings())
        let client = LMStudioClient(transport: { request in
            #expect(request.url?.host == "127.0.0.1")
            let data = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["model"] as? String == OCRSettings().model)
            let responseFormat = try #require(json["response_format"] as? [String: Any])
            let jsonSchema = try #require(responseFormat["json_schema"] as? [String: Any])
            let schema = try #require(jsonSchema["schema"] as? [String: Any])
            #expect((schema["required"] as? [String])?.contains("illustrations") == true)
            let messages = try #require(json["messages"] as? [[String: Any]])
            let contents = try #require(messages.last?["content"] as? [[String: Any]])
            let imageURL = try #require(contents.last?["image_url"] as? [String: String])
            let value = try #require(imageURL["url"])
            let prefix = "data:image/jpeg;base64,"
            #expect(value.hasPrefix(prefix))
            #expect(Data(base64Encoded: String(value.dropFirst(prefix.count))) == expected)
            let response = OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "本文")], illustrations: [OCRIllustration(x: 0, y: 0.5, width: 1, height: 0.5, beforeBlock: 1, description: "図")])
            let resultData = try JSONEncoder().encode(response)
            return try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": String(decoding: resultData, as: UTF8.self)], "finish_reason": "stop"]]])
        })
        var settings = OCRSettings(); settings.endpoint = "http://localhost:1234"
        let response = try await client.recognize(page: page, settings: settings)
        #expect(response.result?.blocks.first?.text == "本文")
        #expect(response.result?.illustrations?.first?.beforeBlock == 1)
    }
    @Test func sharedSessionDisablesProxiesAndRemoteEndpointRemainsBlocked() async throws {
        let first = LMStudioClient.defaultSession
        #expect(first === LMStudioClient.defaultSession)
        let delegate = try #require(first.delegate as? NoRedirect)
        let local = try #require(URL(string: "http://127.0.0.1:1234/"))
        let remote = try #require(URL(string: "http://example.com/"))
        let task = first.dataTask(with: local)
        let redirect = try #require(HTTPURLResponse(url: local, statusCode: 302, httpVersion: nil, headerFields: ["Location": remote.absoluteString]))
        delegate.urlSession(first, task: task, willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: remote)) { target in #expect(target == nil) }
        task.cancel()
        let proxy = try #require(first.configuration.connectionProxyDictionary)
        #expect(proxy["HTTPEnable"] as? Int == 0)
        #expect(proxy["HTTPSEnable"] as? Int == 0)
        #expect(proxy["SOCKSEnable"] as? Int == 0)
        let client = LMStudioClient(transport: { _ in Issue.record("Remote endpoint must not reach transport"); return Data() })
        var settings = OCRSettings(); settings.endpoint = "http://example.com:1234"
        do { _ = try await client.checkConnection(settings: settings); Issue.record("Remote endpoint accepted") }
        catch LMStudioError.invalidEndpoint { }
        catch { Issue.record("Unexpected error: \(error)") }
    }

}
