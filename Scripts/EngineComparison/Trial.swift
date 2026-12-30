import Foundation

enum Route: String, Encodable {
    case http, direct, candidate
}

enum Experiment: String {
    case standard = ""
    case profile = "--profile-metal"
    case rows2 = "--iq3-rows2"
    case controlled = "--compare-iq3"
    case controlledXXS = "--compare-iq3-xxs"

    func order(round: Int) -> [Route] {
        let reverse = round.isMultiple(of: 2)
        guard self == .controlled || self == .controlledXXS else {
            return reverse ? [.direct, .http] : [.http, .direct]
        }
        // Balance positions every three rounds and all permutations every six.
        // The two workers always swap their relative order on successive rounds.
        let sequence: [[Route]] = [
            [.http, .direct, .candidate], [.candidate, .http, .direct], [.direct, .candidate, .http],
            [.http, .candidate, .direct], [.direct, .http, .candidate], [.candidate, .direct, .http]
        ]
        return sequence[(round - 1) % sequence.count]
    }
}

struct Comparison: Encodable {
    let round: Int
    let directFirst: Bool?
    let executionOrder: [Route]?
    let page: Int
    let fixture: String
    let bodySHA256: String
    let sortedBodySHA256: String
    let prepareMS: Double
    let httpLoadMS, directLoadMS: Double
    let candidateLoadMS: Double?
    let http, direct: Measurement
    let candidate: Measurement?
    let sameOutput: Bool
    let candidateMatchesDirect, candidateMatchesHTTP: Bool?
    let baselineStable: Bool?

    var equivalent: Bool {
        sameOutput && baselineStable != false && candidateMatchesDirect != false && candidateMatchesHTTP != false
    }

    var accurate: Bool { http.accepted && direct.accepted && candidate?.accepted != false }

    init(round: Int, experiment: Experiment, index: Int, frozen: FrozenPage,
         runs: [Route: ComparisonRun], firstBaseline: [Reply]?) throws {
        let order = experiment.order(round: round)
        guard Set(runs.keys) == Set(order), runs.values.allSatisfy({ $0.replies.indices.contains(index) }),
              let server = runs[.http], let worker = runs[.direct] else {
            throw OCRClientError.invalidResponse
        }
        let a = server.replies[index], b = worker.replies[index]
        let c = runs[.candidate]?.replies[index]
        self.round = round
        directFirst = c == nil ? order.first == .direct : nil
        executionOrder = c == nil ? nil : order
        page = index + 1
        fixture = frozen.fixture.id
        bodySHA256 = frozen.digest
        sortedBodySHA256 = frozen.sortedDigest
        prepareMS = frozen.prepareMS
        httpLoadMS = server.loadMS
        directLoadMS = worker.loadMS
        candidateLoadMS = runs[.candidate]?.loadMS
        http = Measurement(a, fixture: frozen.fixture)
        direct = Measurement(b, fixture: frozen.fixture)
        candidate = c.map { Measurement($0, fixture: frozen.fixture) }
        sameOutput = a.matches(b)
        candidateMatchesDirect = c?.matches(b)
        candidateMatchesHTTP = c?.matches(a)
        baselineStable = firstBaseline?[index].matches(a)
    }
}

// Ordered delivery times measured at the pipe. Neither GPU times nor the
// overlapping request latencies are additive in the two-slot worker.
struct PagePairTrial: Encodable {
    struct Result: Encodable {
        let firstMS, totalMS, loadMS: Double
        let peakRSSBytes: Int
        let pages: [Measurement]
        init(_ run: ComparisonRun, inputs: [FrozenPage], paired: Bool) throws {
            guard run.replies.count == 2, inputs.count == 2,
                  let first = run.replies[0].roundTripMS, let last = run.replies[1].roundTripMS,
                  let rss = run.replies[1].peak_rss_bytes, first > 0, last > 0, rss > 0,
                  !paired || last >= first else { throw OCRClientError.invalidResponse }
            firstMS = first
            totalMS = paired ? last : first + last
            loadMS = run.loadMS
            peakRSSBytes = rss
            pages = zip(run.replies, inputs).map { Measurement($0, fixture: $1.fixture) }
        }
    }
    let round: Int
    let pairFirst: Bool
    let bodySHA256: [String]
    let serial, pair: Result
    let pairedDecodes: Int
    let sameOutput, baselineStable: [Bool]

    static func run(_ engines: Backends, inputs: [FrozenPage], rounds: Int, encoder: JSONEncoder) throws -> Int32 {
        guard inputs.count == 2 else { throw OCRClientError.invalidResponse }
        var reference: [Reply]?
        var equivalent = true, accurate = true
        for round in 1...rounds {
            let reverse = round.isMultiple(of: 2)
            let a = try engines.direct(inputs, mode: reverse ? .pair : .standard)
            let b = try engines.direct(inputs, mode: reverse ? .standard : .pair)
            let (serial, pair) = reverse ? (b, a) : (a, b)
            let baseline = reference ?? serial.replies
            let report = try Self(round: round, pairFirst: reverse, bodySHA256: inputs.map(\.digest),
                serial: Result(serial, inputs: inputs, paired: false), pair: Result(pair, inputs: inputs, paired: true),
                pairedDecodes: pair.replies.last?.pairedDecodes ?? 0,
                sameOutput: zip(serial.replies, pair.replies).map { $0.matches($1) },
                baselineStable: zip(baseline, serial.replies).map { $0.matches($1) })
            reference = baseline
            equivalent = equivalent && !report.sameOutput.contains(false) && !report.baselineStable.contains(false)
            accurate = accurate && (report.serial.pages + report.pair.pages).allSatisfy(\.accepted)
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
        }
        return !equivalent ? 1 : accurate ? 0 : 3
    }
}

// Both workers use two slots. Only the candidate enables the 6656-column entry.
struct FixedTrial: Encodable {
    let round: Int
    let fixedFirst: Bool
    let bodySHA256: [String]
    let stock, fixed: PagePairTrial.Result
    let stockDecodes, fixedDecodes, fixedCalls: Int
    let sameOutput, baselineStable: [Bool]

    static func run(_ engines: Backends, inputs: [FrozenPage], rounds: Int, encoder: JSONEncoder) throws -> Int32 {
        var reference: [Reply]?
        var equivalent = true, accurate = true
        for round in 1...rounds {
            let reverse = round.isMultiple(of: 2)
            let a = try engines.direct(inputs, mode: reverse ? .fixedPair : .pair)
            let b = try engines.direct(inputs, mode: reverse ? .pair : .fixedPair)
            let (stock, fixed) = reverse ? (b, a) : (a, b)
            let baseline = reference ?? stock.replies
            let report = try Self(round: round, fixedFirst: reverse, bodySHA256: inputs.map(\.digest),
                stock: .init(stock, inputs: inputs, paired: true), fixed: .init(fixed, inputs: inputs, paired: true),
                stockDecodes: stock.replies.last?.pairedDecodes ?? 0, fixedDecodes: fixed.replies.last?.pairedDecodes ?? 0,
                fixedCalls: fixed.replies.last?.fixedCalls ?? 0,
                sameOutput: zip(stock.replies, fixed.replies).map { $0.matches($1) },
                baselineStable: zip(baseline, stock.replies).map { $0.matches($1) })
            reference = baseline
            equivalent = equivalent && !report.sameOutput.contains(false) && !report.baselineStable.contains(false)
            accurate = accurate && (report.stock.pages + report.fixed.pages).allSatisfy(\.accepted)
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
        }
        return !equivalent ? 1 : accurate ? 0 : 3
    }
}
