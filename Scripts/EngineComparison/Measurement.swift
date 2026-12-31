import CryptoKit
import Foundation

struct FrozenPage {
    let fixture: RuntimeRegressionCorpus.Fixture
    let body: Data
    let digest: String
    let sortedDigest: String
    let prepareMS: Double

    // Diagnostic only. Schema key order can affect generation, so never send
    // this re-encoding to a worker or use it as proof of byte equality.
    static func sortedJSONDigest(_ data: Data) throws -> String {
        try autoreleasepool {
            let object = try JSONSerialization.jsonObject(with: data)
            let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            return SHA256.hash(data: sorted).map { String(format: "%02x", $0) }.joined()
        }
    }

    init(fixture: RuntimeRegressionCorpus.Fixture, directory: URL, settings: OCRSettings) throws {
        self.fixture = fixture
        let page = OCRPage(sourceURL: directory.appendingPathComponent(fixture.image), order: 0)
        let start = ContinuousClock.now
        body = try OCRClient.preparePayload(page: page, settings: settings)
        prepareMS = elapsedMS(since: start)
        guard !body.contains(10) else { throw OCRClientError.invalidResponse }
        digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        sortedDigest = try Self.sortedJSONDigest(body)
    }
}

func elapsedMS(since start: ContinuousClock.Instant) -> Double {
    let parts = start.duration(to: .now).components
    return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
}

struct Timings: Codable {
    let prompt_n, predicted_n, cache_n: Int
    let prompt_ms, predicted_ms: Double
}

struct MetalSample: Codable {
    struct Group: Codable {
        let op, sourceType: String
        let lhs, rhs: [Int]
        let nodes, calls: Int
        let gpuMS: Double
        var functions: [String]?
        var matrixBytes: Int?

        var isValid: Bool {
            !op.isEmpty && !sourceType.isEmpty && lhs.count == 4 && rhs.count == 4 &&
                (lhs + rhs).allSatisfy { $0 >= 0 } && nodes > 0 && calls > 0 && gpuMS.isFinite && gpuMS > 0
        }
    }

    let afterTokens, invalidTimestamps: Int
    let groups: [Group]
    var samples: Int?

    var isComplete: Bool {
        afterTokens == 8 && invalidTimestamps == 0 && !groups.isEmpty && groups.allSatisfy(\.isValid)
    }
}

struct PairProfile: Codable {
    let both, tail: MetalSample
    let tailDecodes: Int

    func valid(pairedDecodes: Int) -> Bool {
        func check(_ sample: MetalSample, count: Int, width: Int) -> Bool {
            let expected = [9, 25, 41].filter { $0 <= count }.count
            guard expected > 0, sample.samples == expected, sample.isComplete else { return false }
            let matrices = sample.groups.filter { $0.op == "MUL_MAT" }
            return !matrices.isEmpty && matrices.allSatisfy {
                $0.rhs[1] == width && ($0.matrixBytes ?? 0) > 0 &&
                $0.functions?.isEmpty == false && $0.functions?.contains("unknown") == false
            }
        }
        return check(both, count: pairedDecodes, width: 2) && check(tail, count: tailDecodes, width: 1)
    }
}

// Not Encodable: response text must never be included in benchmark reports.
struct Reply: Decodable {
    let content: String
    let finish_reason: String
    let timings: Timings
    let elapsed_ms: Double
    var roundTripMS: Double?
    let image_encode_ms, grammar_ms: Double?
    let image_encode_calls, grammar_calls, peak_rss_bytes: Int?
    var metal: MetalSample?
    var iq3Rows2Calls: Int?
    var iq3XXSRows2Calls: Int?
    var gpuWindows: [[Double]]?
    var cpuMS: Double?
    var fixedCalls: Int?
    var packMS, pairImageMS: Double?
    var packMMA, packSingle: Int?
    var pairedDecodes: Int?
    var pairProfile: PairProfile?
    var pageIndex: Int?

    static func http(_ data: Data, elapsed: Double) throws -> Reply {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
                let finish_reason: String
            }
            let choices: [Choice]
            let timings: Timings
        }
        let completion = try JSONDecoder().decode(Completion.self, from: data)
        guard completion.choices.count == 1, let choice = completion.choices.first else {
            throw OCRClientError.invalidResponse
        }
        return Reply(content: choice.message.content, finish_reason: choice.finish_reason,
                     timings: completion.timings, elapsed_ms: elapsed, image_encode_ms: nil, grammar_ms: nil,
                     image_encode_calls: nil, grammar_calls: nil, peak_rss_bytes: nil)
    }

    func matches(_ other: Reply) -> Bool {
        finish_reason == other.finish_reason && content.utf8.elementsEqual(other.content.utf8)
    }
}

// Keep descriptions out of the report, even when they differ.
enum IllustrationDifference: String, Encodable {
    case missingArray, count, bounds, beforeBlock, description

    static func compare(_ actual: [OCRIllustration]?, to expected: [OCRIllustration]) -> [Self] {
        guard let actual else { return [.missingArray] }
        guard actual.count == expected.count else { return [.count] }
        let pairs = zip(actual, expected)
        var differences: [Self] = []
        if pairs.contains(where: { $0.rect != $1.rect }) { differences.append(.bounds) }
        if pairs.contains(where: { $0.beforeBlock != $1.beforeBlock }) { differences.append(.beforeBlock) }
        if pairs.contains(where: { $0.description != $1.description }) { differences.append(.description) }
        return differences
    }
}

// Compare normalized frames in reading order without recording coordinates or text.
// This describes the mismatch and never relaxes the exact-match quality check.
struct IllustrationOverlap: Encodable {
    let coverage, intersectionOverUnion: Double
    let containsReference, wholePage: Bool

    init?(_ actual: OCRIllustration, _ expected: OCRIllustration) {
        let page = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard actual.width > 0, actual.height > 0, expected.width > 0, expected.height > 0,
              Illustration.valid(actual.rect), Illustration.valid(expected.rect) else { return nil }
        let observed = actual.rect.intersection(page)
        let reference = expected.rect.intersection(page)
        func area(_ box: CGRect) -> Double { box.isEmpty ? 0 : box.width * box.height }
        let target = area(reference), measured = area(observed)
        guard target > 0, measured > 0 else { return nil }
        let common = min(area(reference.intersection(observed)), target, measured)
        containsReference = observed.contains(reference)
        wholePage = observed == page
        coverage = containsReference ? 1 : common / target
        intersectionOverUnion = common / (target + measured - common)
    }

    static func compare(_ actual: [OCRIllustration]?, to expected: [OCRIllustration]) -> [Self?]? {
        guard let actual, !expected.isEmpty, actual.count == expected.count else { return nil }
        return zip(actual, expected).map { Self($0, $1) }
    }
}

// A missing number may be tolerated by the corpus. A wrong number never is.
// Keep the observed values (including running headers) out of the report.
struct PageChecks: Encodable {
    enum NumberStatus: String, Encodable { case matched, missing, unexpected, wrong }
    let pageNumber: NumberStatus
    let pageTypeMatches, runningHeadersMatch, hasUncertainTexts: Bool
    let fromPreviousMatches, toNextMatches: Bool

    init(_ result: OCRResult, expected: OCRResult) {
        if result.pageNumber == expected.pageNumber { pageNumber = .matched }
        else if result.pageNumber == nil { pageNumber = .missing }
        else if expected.pageNumber == nil { pageNumber = .unexpected }
        else { pageNumber = .wrong }
        pageTypeMatches = result.pageType == expected.pageType
        runningHeadersMatch = result.runningHeaders == expected.runningHeaders
        hasUncertainTexts = !result.uncertainTexts.isEmpty
        fromPreviousMatches = result.continuesFromPreviousPage == expected.continuesFromPreviousPage
        toNextMatches = result.continuesToNextPage == expected.continuesToNextPage
    }
}

struct Measurement: Encodable {
    let timings: Timings
    let elapsedMS: Double
    let handlerMS: Double?
    let finishReason: String
    let imageEncodeMS, grammarMS: Double?
    let imageEncodeCalls, grammarCalls, peakRSSBytes: Int?
    let metal: MetalSample?
    let iq3Rows2Calls: Int?
    let iq3XXSRows2Calls: Int?
    let metric: RuntimePageMetric?
    let pageChecks: PageChecks?
    let illustrationDifferences: [IllustrationDifference]?
    let illustrationOverlap: [IllustrationOverlap?]?
    let continuityMatches, illustrationsMatch, accepted: Bool

    init(_ reply: Reply, fixture: RuntimeRegressionCorpus.Fixture) {
        timings = reply.timings
        elapsedMS = reply.roundTripMS ?? reply.elapsed_ms
        handlerMS = reply.roundTripMS == nil ? nil : reply.elapsed_ms
        finishReason = reply.finish_reason
        imageEncodeMS = reply.image_encode_ms
        imageEncodeCalls = reply.image_encode_calls
        grammarMS = reply.grammar_ms
        grammarCalls = reply.grammar_calls
        peakRSSBytes = reply.peak_rss_bytes
        metal = reply.metal
        iq3Rows2Calls = reply.iq3Rows2Calls
        iq3XXSRows2Calls = reply.iq3XXSRows2Calls
        guard let result = try? JSONDecoder().decode(OCRResult.self, from: Data(reply.content.utf8)) else {
            metric = nil
            pageChecks = nil
            continuityMatches = false
            illustrationDifferences = nil
            illustrationOverlap = nil
            illustrationsMatch = false
            accepted = false
            return
        }
        let score = RuntimeRegressionCorpus.metric(fixture: fixture, result: result, seconds: elapsedMS / 1000)
        metric = score
        let checks = PageChecks(result, expected: fixture.expected)
        pageChecks = checks
        continuityMatches = checks.fromPreviousMatches && checks.toNextMatches
        let reference = fixture.expected.illustrations ?? []
        illustrationDifferences = IllustrationDifference.compare(result.illustrations, to: reference)
        illustrationOverlap = IllustrationOverlap.compare(result.illustrations, to: reference)
        illustrationsMatch = result.illustrations == reference
        accepted = finishReason == "stop" && illustrationsMatch &&
            RuntimeRegressionCorpus.accepts(fixture: fixture, result: result, metric: score)
    }
}
