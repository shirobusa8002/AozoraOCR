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
