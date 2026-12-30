import Foundation

enum BookSchedule: String, CaseIterable, Encodable {
    case serial, pairs, firstThenPairs
    var mode: WorkerMode {
        switch self {
        case .serial: .standard
        case .pairs: .pairs
        case .firstThenPairs: .firstThenPairs
        }
    }

    static func order(round: Int) -> [Self] {
        let modes = allCases
        let offset = (round - 1) % modes.count
        let rotated = Array(modes[offset...] + modes[..<offset])
        return ((round - 1) / modes.count).isMultiple(of: 2) ? rotated : Array(rotated.reversed())
    }
}

// One complete six-page run per line, never provisional pages or OCR content.
struct BookTrial: Encodable {
    let round: Int
    let schedule: BookSchedule
    let groupSizes: [Int]
    let pairedDecodes: [Int]
    let loadMS, firstMS, totalMS: Double
    let deliveredMS: [Double]
    let peakRSSBytes: Int
    let matchesInitialSerial: [Bool]
    let pages: [SyntheticAudit]

    static func run(_ engines: Backends, inputs: [FrozenPage], directory: URL, rounds: Int,
                    encoder: JSONEncoder) throws -> Int32 {
        var baseline: [Reply]?
        var equivalent = true, accurate = true
        for round in 1...rounds {
            for schedule in BookSchedule.order(round: round) {
                let run = try engines.direct(inputs, mode: schedule.mode)
                guard let first = run.deliveredMS.first, let last = run.deliveredMS.last,
                      let rss = run.replies.last?.peak_rss_bytes, rss > 0 else { throw OCRClientError.invalidResponse }
                if baseline == nil { baseline = run.replies }
                let matches = zip(baseline!, run.replies).map { $0.matches($1) }
                let audit = try SyntheticAudit.run(pages: inputs, directory: directory, replies: run.replies)
                let report = Self(round: round, schedule: schedule,
                    groupSizes: schedule.mode.groups(inputs.count).map(\.count),
                    pairedDecodes: run.replies.compactMap(\.pairedDecodes),
                    loadMS: run.loadMS, firstMS: first, totalMS: last, deliveredMS: run.deliveredMS,
                    peakRSSBytes: rss, matchesInitialSerial: matches, pages: audit)
                equivalent = equivalent && !matches.contains(false)
                accurate = accurate && audit.allSatisfy { $0.measurement.accepted }
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
            }
        }
        return !equivalent ? 1 : accurate ? 0 : 3
    }
}
