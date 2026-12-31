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

// Both workers use two slots. In A/A mode the fixed fields describe a second stock run.
struct FixedTrial: Encodable {
    let round: Int
    let experiment: String
    let fixedFirst: Bool
    let bodySHA256: [String]
    let stock, fixed: PagePairTrial.Result
    let stockDecodes, fixedDecodes, fixedCalls: Int
    let sameOutput, baselineStable: [Bool]

    static func run(_ engines: Backends, candidate: WorkerMode, inputs: [FrozenPage], rounds: Int, encoder: JSONEncoder) throws -> Int32 {
        var reference: [Reply]?
        var equivalent = true, accurate = true
        for round in 1...rounds {
            let reverse = round.isMultiple(of: 2)
            let a = try engines.direct(inputs, mode: reverse ? candidate : .pair)
            let b = try engines.direct(inputs, mode: reverse ? .pair : candidate)
            let (stock, fixed) = reverse ? (b, a) : (a, b)
            let baseline = reference ?? stock.replies
            let report = try Self(round: round, experiment: candidate == .pair ? "compare-aa" : "compare-fixed-s",
                fixedFirst: reverse, bodySHA256: inputs.map(\.digest),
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

// Vary one placement at a time. The model has 52 transformer blocks plus output.
enum CPUVariant: String, CaseIterable, Codable {
    case stock, firstLayer, projector

    static func order(_ round: Int, includeProjector: Bool) -> [Self] {
        let modes = includeProjector ? allCases : [.stock, .firstLayer]
        let start = (round - 1) % modes.count
        return Array(modes[start...] + modes[..<start])
    }

    func arguments(_ base: [String]) throws -> [String] {
        var args = base
        guard let i = args.firstIndex(of: "--n-gpu-layers"), i+1 < args.count,
              args[i+1] == "99", !args.contains("--no-mmproj-offload") else {
            throw OCRClientError.invalidResponse
        }
        if self == .firstLayer { args[i+1] = "52" }
        if self == .projector { args.append("--no-mmproj-offload") }
        return args
    }
}

struct CPUPlacement: Codable {
    let layers: Int
    let cpuLayers: [Int]
    let gpuOutput, gpuProjector: Bool
    let threads, batchThreads: Int

    func matches(_ variant: CPUVariant) -> Bool {
        layers == 52 && cpuLayers == (variant == .firstLayer ? [0] : []) &&
        gpuOutput && gpuProjector == (variant != .projector) && threads > 0 && batchThreads > 0
    }
}

struct CPUTrial: Encodable {
    let round: Int
    let bodySHA256: [String]
    let variant: CPUVariant
    // Mark the three-way run even if the projector fails before it emits a row.
    let includeProjector: Bool?
    let placement: CPUPlacement
    let loadMS: Double
    let cpuMS: [Double]
    let pages: [Measurement]
    let sameOutput: [Bool]

    static func run(_ engines: Backends, inputs: [FrozenPage], rounds: Int, encoder: JSONEncoder,
                    includeProjector: Bool) throws -> Int32 {
        var reference: [Reply]?
        var equivalent = true, accurate = true
        for round in 1...rounds {
            for variant in CPUVariant.order(round, includeProjector: includeProjector) {
                FileHandle.standardError.write(Data("CPU trial round \(round) \(variant.rawValue)\n".utf8))
                let trial = try engines.direct(inputs, cpu: variant)
                guard let placement = trial.placement, trial.replies.count == inputs.count else {
                    throw OCRClientError.invalidResponse
                }
                // The first run is always stock. Keep that reference even on reversed rounds.
                let baseline = reference ?? trial.replies
                reference = baseline
                let report = Self(round: round, bodySHA256: inputs.map(\.digest), variant: variant,
                    includeProjector: includeProjector ? true : nil,
                    placement: placement, loadMS: trial.loadMS, cpuMS: trial.replies.compactMap(\.cpuMS),
                    pages: zip(trial.replies, inputs).map { Measurement($0, fixture: $1.fixture) },
                    sameOutput: zip(baseline, trial.replies).map { $0.matches($1) })
                equivalent = equivalent && !report.sameOutput.contains(false)
                accurate = accurate && report.pages.allSatisfy(\.accepted)
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
            }
        }
        return !equivalent ? 1 : accurate ? 0 : 3
    }
}

// Compare equal two-slot schedules. Each line is durable before launching
// another worker. Aggregate image time only after both requests complete.
struct PackTrial: Encodable {
    let round: Int
    let packed, audit: Bool
    let loadMS, packMS: Double
    let deliveredMS, pairImageMS: [Double]
    let peakRSSBytes: Int
    let pressureWarning: Bool
    let pairedDecodes: [Int]
    let mmaCalls, singleCalls: [Int]?
    let bodySHA256: [String]
    let sameOutput: [Bool]
    let pages: [Measurement]

    static func run(_ engines: Backends, inputs: [FrozenPage], rounds: Int, audit: Bool,
                    encoder: JSONEncoder) throws -> Int32 {
        guard !audit || rounds == 1 else { throw OCRClientError.invalidResponse }
        var initial: [Reply]?
        var equivalent = true, accurate = true
        for round in 1...rounds {
            let modes: [WorkerMode] = audit ? [.packAudit] :
                (round.isMultiple(of: 2) ? [.packed, .packControl] : [.packControl, .packed])
            for mode in modes {
                let warning = DispatchSemaphore(value: 0)
                let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
                pressure.setEventHandler { warning.signal() }
                pressure.resume()
                defer { pressure.cancel() }
                let run = try engines.direct(inputs, mode: mode)
                let packed = mode != .packControl
                let ends = run.replies.filter { $0.pairedDecodes != nil }
                let mma = ends.compactMap(\.packMMA), single = ends.compactMap(\.packSingle)
                guard let ms = ends.first?.packMS, packed ? ms > 0 : ms == 0,
                      let rss = ends.last?.peak_rss_bytes, rss > 0,
                      ends.count * 2 == inputs.count,
                      ends.allSatisfy({ $0.packMS == ms && ($0.pairImageMS ?? 0) > 0 }),
                      audit ? (mma.count == ends.count && single.count == ends.count) :
                        (mma.isEmpty && single.isEmpty) else { throw OCRClientError.invalidResponse }
                if initial == nil { initial = run.replies }
                let matches = zip(initial!, run.replies).map { $0.matches($1) && $0.timings.predicted_n == $1.timings.predicted_n }
                let report = Self(round: round, packed: packed, audit: audit, loadMS: run.loadMS, packMS: ms,
                    deliveredMS: run.deliveredMS, pairImageMS: ends.compactMap(\.pairImageMS), peakRSSBytes: rss,
                    pressureWarning: warning.wait(timeout: .now()) == .success,
                    pairedDecodes: ends.compactMap(\.pairedDecodes), mmaCalls: audit ? mma : nil,
                    singleCalls: audit ? single : nil, bodySHA256: inputs.map(\.digest), sameOutput: matches,
                    pages: zip(run.replies, inputs).map { Measurement($0, fixture: $1.fixture) })
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
                if audit && (mma != report.pairedDecodes.map({ $0*56 }) || !single.contains(where: { $0 > 0 })) {
                    throw MetalSampleError.unexpectedOrIncomplete
                }
                equivalent = equivalent && !matches.contains(false)
                accurate = accurate && report.pages.allSatisfy(\.accepted)
            }
        }
        return !equivalent ? 1 : accurate ? 0 : 3
    }
}
