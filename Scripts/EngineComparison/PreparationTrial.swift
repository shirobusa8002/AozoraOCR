import CryptoKit
import Darwin
import Foundation

// Metal GPUStartTime/GPUEndTime and systemUptime are seconds on the host uptime clock.
struct PreparedInput: Sendable {
    let body: Data
    let start, end: Double
    let stages: [String: Double]

    init(page: OCRPage, settings: OCRSettings) throws {
        let begin = ProcessInfo.processInfo.systemUptime
        var previous = begin
        var times = [String: Double]()
        body = try OCRClient.preparePayload(page: page, settings: settings, sortedKeys: true) { stage in
            let now = ProcessInfo.processInfo.systemUptime
            times[stage.rawValue] = (now - previous) * 1000
            previous = now
        }
        end = ProcessInfo.processInfo.systemUptime
        start = begin
        stages = times
        guard !body.contains(10), times.count == PreparationStage.allCases.count else {
            throw OCRClientError.invalidResponse
        }
    }
}

// One producer and one consumer. No model request is issued by this queue.
final class PendingInput: @unchecked Sendable {
    private let condition = NSCondition()
    private var result: Result<PreparedInput, Error>?

    init(page: OCRPage, settings: OCRSettings) {
        // Leave time for the worker to parse the JPEG and start the Metal graph.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            let value = Result { try PreparedInput(page: page, settings: settings) }
            condition.lock()
            result = value
            condition.signal()
            condition.unlock()
        }
    }

    func take() throws -> PreparedInput {
        condition.lock()
        defer { condition.unlock() }
        while result == nil { condition.wait() }
        return try result!.get()
    }
}

final class PreparationTrial {
    struct Sample: Encodable {
        let bodySHA256: String
        let bytes: Int
        let stageMS: [String: Double]
        let prepareMS, waitMS, overlapMS, gpuOverlapMS: Double
    }

    static func overlap(_ start: Double, _ end: Double, _ windows: [[Double]]) throws -> Double {
        guard windows.allSatisfy({ $0.count == 2 && $0[0] > 0 && $0[1] > $0[0] }) else {
            throw OCRClientError.invalidResponse
        }
        var cursor = start, sum = 0.0
        for window in windows.sorted(by: { $0[0] < $1[0] }) {
            sum += max(0, min(end, window[1]) - max(cursor, window[0]))
            cursor = max(cursor, window[1])
        }
        return sum * 1000
    }

    let pages: [OCRPage]
    let settings: OCRSettings
    let prefetch: Bool
    private var pending: PendingInput?
    private var sentAt = 0.0
    private var receivedAt = 0.0
    private var windows = [[Double]]()
    private(set) var samples = [Sample]()

    init(pages: [OCRPage], settings: OCRSettings, prefetch: Bool) {
        self.pages = pages
        self.settings = settings
        self.prefetch = prefetch
    }

    func body(_ index: Int) throws -> Data {
        let start = ContinuousClock.now
        let input = try pending?.take() ?? PreparedInput(page: pages[index], settings: settings)
        pending = nil
        let wait = elapsedMS(since: start)
        let overlap = max(0, min(receivedAt, input.end) - max(sentAt, input.start)) * 1000
        let gpu = try Self.overlap(input.start, input.end, windows)
        let digest = SHA256.hash(data: input.body).map { String(format: "%02x", $0) }.joined()
        samples.append(Sample(bodySHA256: digest, bytes: input.body.count, stageMS: input.stages,
                              prepareMS: (input.end-input.start)*1000, waitMS: wait,
                              overlapMS: overlap, gpuOverlapMS: gpu))
        return input.body
    }

    func sent(_ index: Int) {
        sentAt = ProcessInfo.processInfo.systemUptime
        if prefetch && index+1 < pages.count {
            pending = PendingInput(page: pages[index+1], settings: settings)
        }
    }

    func received(_ reply: Reply) throws {
        receivedAt = ProcessInfo.processInfo.systemUptime
        guard let times = reply.gpuWindows, !times.isEmpty, times.count <= 256,
              try Self.overlap(sentAt, receivedAt, times) > 0 else { throw OCRClientError.invalidResponse }
        windows = times
    }

    struct Report: Encodable {
        let round: Int
        let prefetch: Bool
        let loadMS: Double
        let deliveredMS: [Double]
        let samples: [Sample]
        let pages: [Measurement]
        let sameOutput: [Bool]
        let cliPeakRSSBytes: Int
    }

    static func run(_ engines: Backends, fixtures: [RuntimeRegressionCorpus.Fixture], directory: URL,
                    rounds: Int, encoder: JSONEncoder) throws -> Int32 {
        guard fixtures.count >= 2 else { throw OCRClientError.invalidResponse }
        let pages = fixtures.enumerated().map { OCRPage(sourceURL: directory.appendingPathComponent($1.image), order: $0) }
        var reference: [Reply]?
        var hashes: [String]?
        var equivalent = true, accurate = true
        for round in 1...rounds {
            let reverse = round.isMultiple(of: 2)
            for prefetch in [reverse, !reverse] {
                let trial = PreparationTrial(pages: pages, settings: engines.settings, prefetch: prefetch)
                let run = try engines.direct([], preparation: trial)
                let current = trial.samples.map(\.bodySHA256)
                guard current.count == pages.count, current == (hashes ?? current) else {
                    throw OCRClientError.invalidResponse
                }
                hashes = current
                reference = reference ?? run.replies
                var usage = rusage()
                guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw OCRClientError.invalidResponse }
                let report = Report(round: round, prefetch: prefetch, loadMS: run.loadMS,
                    deliveredMS: run.deliveredMS, samples: trial.samples,
                    pages: zip(run.replies, fixtures).map { Measurement($0, fixture: $1) },
                    sameOutput: zip(reference!, run.replies).map { $0.matches($1) },
                    cliPeakRSSBytes: Int(usage.ru_maxrss))
                equivalent = equivalent && !report.sameOutput.contains(false)
                accurate = accurate && report.pages.allSatisfy(\.accepted)
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
            }
        }
        return !equivalent ? 1 : accurate ? 0 : 3
    }
}
