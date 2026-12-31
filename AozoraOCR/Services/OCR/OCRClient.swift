import Foundation

struct OCRResponse: Sendable {
    var result: OCRResult?
    var rawResponse: String
    var needsReview: Bool
}
enum OCRClientError: LocalizedError {
    case invalidEndpoint, disconnected(String), server(String), modelMissing, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "接続先には HTTP のローカルホストだけを指定してください。"
        case .disconnected(let detail): "推論サーバーに接続できません。状態を確認してください: \(detail)"
        case .server(let detail): "推論サーバーエラー: \(detail)"
        case .modelMissing: "指定モデルが見つかりません。サーバーで指定のモデルをロードしてください。"
        case .invalidResponse: "推論サーバーの応答を解析できません。"
        }
    }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
struct OCRClient: Sendable {
    /// A single isolated session allows local HTTP connections to be reused across pages.
    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()
    /// An injected transport enables deterministic local tests without changing endpoint validation.
    var transport: (@Sendable (URLRequest) async throws -> Data)? = nil
    var bearerToken: String? = nil
    private func endpoint(_ settings: OCRSettings, path: String) throws -> URL {
        guard var components = URLComponents(string: settings.endpoint), components.scheme?.lowercased() == "http", let host = components.host?.lowercased(), ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host), components.user == nil, components.password == nil, components.query == nil, components.fragment == nil else { throw OCRClientError.invalidEndpoint }
        if host == "localhost" { components.host = "127.0.0.1" }
        guard let base = components.url else { throw OCRClientError.invalidEndpoint }
        return base.appending(path: path)
    }
    private func request(_ input: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        var request = input
        if let bearerToken { request.setValue("Bearer " + bearerToken, forHTTPHeaderField: "Authorization") }
        if let transport { return try await transport(request) }
        do {
            let (data, response) = try await Self.defaultSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw OCRClientError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else { throw OCRClientError.server("HTTP \(http.statusCode): \(String(data: data.prefix(500), encoding: .utf8) ?? "")") }
            return data
        } catch let error as OCRClientError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw OCRClientError.disconnected(error.localizedDescription)
        }
    }
    func checkConnection(settings: OCRSettings) async throws -> [String] {
        let url = try endpoint(settings, path: "v1/models")
        var req = URLRequest(url: url); req.timeoutInterval = min(settings.timeout, 15)
        struct Models: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        return try JSONDecoder().decode(Models.self, from: await request(req)).data.map(\.id)
    }
    /// Freeze the exact bytes once when comparing inference backends.
    static func preparePayload(page: OCRPage, settings: OCRSettings,
                               sortedKeys: Bool = false, stage: ((PreparationStage) -> Void)? = nil) throws -> Data {
        let prompt = """
        あなたは日本語縦書き書籍のOCRです。右列から左列、各列は上から下に、画像の文字を忠実に転写してください。要約、校正、補完、創作は禁止。段落と全角空白、会話、句読点を保持。ルビは｜親文字《よみ》とし重複させない。認識した傍点は 奇跡［＃「奇跡」に傍点］ の形式で記録。ページ番号と反復する柱は本文と分け、章見出しは保持。挿絵の内容を本文として転写・創作しない。本文と挿絵が混在するときは本文だけをblocksに記録し、挿絵はillustrationsに分ける。illustrationsの範囲は送信画像の左上原点の0〜1座標。beforeBlockは直後の本文ブロックの0始まり番号（末尾はblocksの件数）、descriptionは底本の説明文がある場合のみ転写し、なければ空文字。挿絵だけのページはblocksを空配列にし、illustrationsに画像全体または挿絵の範囲を入れる。不明な文字は推測しない。JSONのみを返す。形式: {"pageType":"body|chapter|illustration|blank|unknown","pageNumber":null,"runningHeaders":[],"blocks":[{"type":"paragraph|dialogue|heading|subheading","text":"..."}],"continuesFromPreviousPage":false,"continuesToNextPage":false,"uncertainTexts":[],"illustrations":[{"x":0.0,"y":0.0,"width":1.0,"height":1.0,"beforeBlock":0,"description":""}]}
        """
        let stringArray: [String: Any] = ["type": "array", "items": ["type": "string"]]
        let block: [String: Any] = ["type": "object", "properties": ["type": ["type": "string", "enum": ["paragraph", "dialogue", "heading", "subheading"]], "text": ["type": "string"]], "required": ["type", "text"], "additionalProperties": false]
        let illustration: [String: Any] = ["type": "object", "properties": [
            "x": ["type": "number", "minimum": 0, "maximum": 1], "y": ["type": "number", "minimum": 0, "maximum": 1],
            "width": ["type": "number", "exclusiveMinimum": 0, "maximum": 1], "height": ["type": "number", "exclusiveMinimum": 0, "maximum": 1],
            "beforeBlock": ["type": "integer", "minimum": 0], "description": ["type": "string"]
        ], "required": ["x", "y", "width", "height", "beforeBlock", "description"], "additionalProperties": false]
        let schema: [String: Any] = ["type": "object", "properties": ["pageType": ["type": "string", "enum": ["body", "chapter", "illustration", "blank", "unknown"]], "pageNumber": ["type": ["string", "null"]], "runningHeaders": stringArray, "blocks": ["type": "array", "items": block], "continuesFromPreviousPage": ["type": "boolean"], "continuesToNextPage": ["type": "boolean"], "uncertainTexts": stringArray, "illustrations": ["type": "array", "items": illustration]], "required": ["pageType", "pageNumber", "runningHeaders", "blocks", "continuesFromPreviousPage", "continuesToNextPage", "uncertainTexts", "illustrations"], "additionalProperties": false]
        // Encode small JSON metadata first, then insert base64 bytes directly into its string.
        // This avoids keeping a JPEG, base64 String and a second JSON-sized buffer alive together.
        return try autoreleasepool {
            let marker = "IMAGE_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let body: [String: Any] = ["model": settings.model, "temperature": settings.temperature, "max_tokens": settings.maxTokens, "stream": false, "reasoning_effort": "low", "response_format": ["type": "json_schema", "json_schema": ["name": "page", "strict": true, "schema": schema]], "messages": [["role": "system", "content": "Reasoning strength: 8."], ["role": "user", "content": [["type": "text", "text": prompt], ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + marker]]]]]]
            let template = try JSONSerialization.data(withJSONObject: body, options: sortedKeys ? [.sortedKeys] : [])
            guard let range = template.range(of: Data(marker.utf8)) else { throw OCRClientError.invalidResponse }
            stage?(.metadata)
            let image = try ImageProcessor().prepareImage(page: page, settings: settings, stage: stage)
            let encoded = image.base64EncodedData()
            stage?(.base64)
            var data = Data(capacity: template.count - range.count + encoded.count)
            data.append(template[..<range.lowerBound]); data.append(encoded); data.append(template[range.upperBound...])
            stage?(.assemble)
            return data
        }
    }
    private func completionRequest(settings: OCRSettings) throws -> URLRequest {
        let url = try endpoint(settings, path: "v1/chat/completions")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = settings.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return req
    }
    /// One attempt, including server timings, through the same localhost-only transport.
    func sendPreparedPayload(_ payload: Data, settings: OCRSettings) async throws -> Data {
        var req = try completionRequest(settings: settings)
        req.httpBody = payload
        return try await request(req)
    }
    func recognize(page: OCRPage, settings: OCRSettings) async throws -> OCRResponse {
        var req = try completionRequest(settings: settings)
        req.httpBody = try Self.preparePayload(page: page, settings: settings)
        struct Completion: Decodable { struct Choice: Decodable { struct Message: Decodable { let content: String? }; let message: Message; let finish_reason: String? }; let choices: [Choice] }
        var raw = ""
        for _ in 0...max(0, min(settings.retries, 5)) {
            let data = try await request(req)
            guard let choice = try? JSONDecoder().decode(Completion.self, from: data).choices.first else { raw = String(data: data, encoding: .utf8) ?? ""; continue }
            raw = choice.message.content ?? ""
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if choice.finish_reason != "length", let bytes = cleaned.data(using: .utf8), let result = try? JSONDecoder().decode(OCRResult.self, from: bytes) {
                return OCRResponse(result: result, rawResponse: raw, needsReview: !result.uncertainTexts.isEmpty || ((result.pageType == .blank || result.pageType == .illustration) && !result.blocks.isEmpty))
            }
        }
        return OCRResponse(result: nil, rawResponse: raw, needsReview: true)
    }
}

// Source compatibility for existing integrations and tests.
typealias LMStudioClient = OCRClient
typealias LMStudioError = OCRClientError
