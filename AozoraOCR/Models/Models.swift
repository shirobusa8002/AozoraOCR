import Foundation
import CoreGraphics

enum PageSide: String, Codable, Sendable { case single, right, left }
enum PageStatus: String, Codable, Sendable { case pending, processing, completed, failed, excluded }
enum PageType: String, Codable, Sendable { case body, chapter, illustration, blank, cover, frontispiece, unknown }
enum BlockType: String, Codable, Sendable { case paragraph, dialogue, heading, subheading }

struct TextBlock: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var type: BlockType
    var text: String
    enum CodingKeys: String, CodingKey { case id, type, text }
    init(id: UUID = UUID(), type: BlockType, text: String) { self.id = id; self.type = type; self.text = text }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        type = try c.decode(BlockType.self, forKey: .type)
        text = try c.decode(String.self, forKey: .text)
    }
}
struct OCRResult: Codable, Equatable, Sendable {
    var pageType: PageType = .unknown
    var pageNumber: String? = nil
    var runningHeaders: [String] = []
    var blocks: [TextBlock] = []
    var continuesFromPreviousPage: Bool = false
    var continuesToNextPage: Bool = false
    var uncertainTexts: [String] = []
    var illustrations: [OCRIllustration]? = nil
}
enum InferenceBackend: String, Codable, CaseIterable, Sendable {
    case embedded, external
    var title: String { self == .embedded ? "内蔵推論" : "外部サーバー" }
}

struct OCRSettings: Codable, Equatable, Sendable {
    var backend: InferenceBackend = .embedded
    var endpoint: String = "http://127.0.0.1:1234"
    var model: String = "huihui-muse-glimmer-1.5-30b-abliterated"
    var temperature: Double = 0
    var maxTokens: Int = 4096
    var maxImageDimension: Int = 2560
    var timeout: Double = 300
    var retries: Int = 2
    var promptVersion: String = "1"
    init() {}
    enum CodingKeys: String, CodingKey {
        case backend, endpoint, model, temperature, maxTokens, maxImageDimension, timeout, retries, promptVersion
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backend = try c.decodeIfPresent(InferenceBackend.self, forKey: .backend) ?? .external
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? endpoint
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? model
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? temperature
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? maxTokens
        maxImageDimension = try c.decodeIfPresent(Int.self, forKey: .maxImageDimension) ?? maxImageDimension
        timeout = try c.decodeIfPresent(Double.self, forKey: .timeout) ?? timeout
        retries = try c.decodeIfPresent(Int.self, forKey: .retries) ?? retries
        promptVersion = try c.decodeIfPresent(String.self, forKey: .promptVersion) ?? promptVersion
    }
}
struct OCRPage: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var sourceURL: URL
    var order: Int
    var side: PageSide = .single
    /// Normalized image coordinates, origin at top left.
    var crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var rotation: Int = 0
    var status: PageStatus = .pending
    var result: OCRResult? = nil
    var rawResponse: String? = nil
    var needsReview: Bool = false
    var isProofread: Bool = false
    var reviewConfirmed: Bool = false
    var reviewReasons: [String] = []
    var errorMessage: String? = nil
    var bookmark: Data? = nil
    var fileSize: Int64? = nil
    var modificationDate: Date? = nil
    var deskewAngle: Double = 0
    var layoutRegions: [LayoutRegion] = []
    var restoredTexts: [String] = []
    var heldTexts: [String] = []
    var excludedTexts: [String] = []
    /// Visual candidate and manual selection do not replace OCR content or exclude a page.
    var suggestedPageType: PageType? = nil
    var pageTypeOverride: PageType? = nil
    var illustrationState: IllustrationState? = nil
}
struct BookProject: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String = ""
    var author: String = ""
    var pages: [OCRPage] = []
    var settings: OCRSettings = OCRSettings()
}

struct LayoutRegion: Codable, Equatable, Sendable {
    var rect: CGRect
    var kind: String
    var needsReview: Bool = false
    var text: String? = nil
}
