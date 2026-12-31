import Darwin
import Foundation

@main
struct Compare {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        let arguments = CommandLine.arguments
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var settings = OCRSettings()
        settings.model = InferenceConnection.modelAlias
        settings.retries = 0
        if arguments.count == 3 && ["--inspect-corpus", "--inspect-inputs"].contains(arguments[1]) {
            do {
                let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
                let corpus = try RuntimeRegressionCorpus.load(directory: directory)
                let output: Data
                if arguments[1] == "--inspect-inputs" {
                    struct Fingerprint: Encodable {
                        let page: Int
                        let bodySHA256, sortedBodySHA256: String
                    }
                    let fingerprints = try corpus.fixtures.enumerated().map { index, fixture in
                        let page = try FrozenPage(fixture: fixture, directory: directory, settings: settings)
                        return Fingerprint(page: index + 1, bodySHA256: page.digest, sortedBodySHA256: page.sortedDigest)
                    }
                    output = try encoder.encode(fingerprints)
                } else {
                    output = try encoder.encode(CorpusInspection(corpus))
                }
                try FileHandle.standardOutput.write(contentsOf: output + Data([10]))
                return
            } catch {
                FileHandle.standardError.write(Data("Failed to inspect corpus. Check references and images.\n".utf8))
                exit(2)
            }
        }
        let checkPack = arguments.count == 6 && arguments[5] == "--check-repack"
        let pack = checkPack || (arguments.count == 6 && arguments[5] == "--compare-repack")
        let prefetch = arguments.count == 6 && arguments[5] == "--compare-prefetch"
        let includeProjector = arguments.count == 6 && arguments[5] == "--compare-cpu-all"
        let cpu = includeProjector || (arguments.count == 6 && arguments[5] == "--compare-cpu")
        let aa = arguments.count == 6 && arguments[5] == "--compare-aa"
        let fixed = arguments.count == 6 && arguments[5] == "--compare-fixed-s"
        let pair = aa || fixed || (arguments.count == 6 && arguments[5] == "--compare-pair")
        let book = arguments.count == 6 && arguments[5] == "--compare-book"
        let audit = arguments.count == 5 && arguments[4] == "--audit-synthetic"
        let profilePair = arguments.count == 5 && arguments[4] == "--profile-pair"
        guard (5...6).contains(arguments.count),
              let experiment = Experiment(rawValue: arguments.count == 6 && !pack && !pair && !book && !cpu && !prefetch ? arguments[5] : ""),
              arguments.count == 5 || pack || pair || book || cpu || prefetch || experiment != .standard,
              let rounds = (audit || profilePair) ? 1 : Int(arguments[4]), (1...100).contains(rounds) else {
            FileHandle.standardError.write(Data("Usage: compare-engine worker runtime corpus rounds [--profile-metal | --iq3-rows2 | --compare-iq3 | --compare-iq3-xxs | --compare-prefetch | --compare-cpu | --compare-cpu-all | --compare-pair | --check-repack | --compare-repack | --compare-aa | --compare-fixed-s | --compare-book]\n       compare-engine worker runtime corpus [--audit-synthetic | --profile-pair]\n       compare-engine [--inspect-corpus | --inspect-inputs] corpus\n".utf8))
            exit(2)
        }
        #if !arch(arm64)
        if pack || prefetch || cpu || pair || book || profilePair || experiment != .standard {
            FileHandle.standardError.write(Data("Metal experiments require an arm64 worker and CLI.\n".utf8))
            exit(2)
        }
        #endif
        let worker = URL(fileURLWithPath: arguments[1])
        let runtime = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let directory = URL(fileURLWithPath: arguments[3], isDirectory: true)
        do {
            let manifest = try RuntimeManifest.load(from: runtime)
            try manifest.verifyFiles(in: runtime)
            guard manifest.commit == RuntimeManifest.bundledCommit else { throw OCRClientError.invalidResponse }
            let corpus = try RuntimeRegressionCorpus.load(directory: directory)
            if (pair || profilePair) && corpus.fixtures.count != 2 {
                FileHandle.standardError.write(Data("Page-pair comparison requires exactly two fixtures.\n".utf8))
                exit(2)
            }
            if (audit || book) && corpus.fixtures.map(\.id) != SyntheticAudit.fixtureIDs {
                FileHandle.standardError.write(Data("Use --extended-comparison to generate the six synthetic pages.\n".utf8))
                exit(2)
            }
            let engines = Backends(runtime: runtime, worker: worker, manifest: manifest,
                                   configuration: .load(), settings: settings)
            if prefetch {
                exit(try PreparationTrial.run(engines, fixtures: corpus.fixtures, directory: directory,
                                              rounds: rounds, encoder: encoder))
            }
            let pages = try corpus.fixtures.map { try FrozenPage(fixture: $0, directory: directory, settings: settings) }
            if (pair || profilePair) && pages[0].sortedDigest == pages[1].sortedDigest { throw OCRClientError.invalidResponse }
            if pack {
                guard (pages.count == 2 && pages[0].sortedDigest != pages[1].sortedDigest) ||
                    corpus.fixtures.map(\.id) == SyntheticAudit.fixtureIDs else { exit(2) }
                exit(try PackTrial.run(engines, inputs: pages, rounds: rounds, audit: checkPack, encoder: encoder))
            }
            if cpu { exit(try CPUTrial.run(engines, inputs: pages, rounds: rounds, encoder: encoder, includeProjector: includeProjector)) }
            if profilePair {
                struct Report: Encodable {
                    let bodySHA256: [String]
                    let pairedDecodes: Int
                    let profile: PairProfile
                    let sameOutput, accepted: [Bool]
                    let generatedTokens: [Int]
                }
                let measured = try engines.direct(pages, mode: .profilePair)
                guard let profile = measured.replies.last?.pairProfile,
                      let count = measured.replies.last?.pairedDecodes else { throw MetalSampleError.unexpectedOrIncomplete }
                let baseline = try engines.direct(pages, mode: .pair)
                let matches = zip(measured.replies, baseline.replies).map { $0.matches($1) }
                let accepted = pages.indices.map { i in
                    Measurement(measured.replies[i], fixture: pages[i].fixture).accepted &&
                    Measurement(baseline.replies[i], fixture: pages[i].fixture).accepted
                }
                let report = Report(bodySHA256: pages.map(\.digest), pairedDecodes: count, profile: profile,
                                    sameOutput: matches, accepted: accepted,
                                    generatedTokens: measured.replies.map { $0.timings.predicted_n })
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
                exit(matches.contains(false) ? 1 : accepted.contains(false) ? 3 : 0)
            }
            if book { exit(try BookTrial.run(engines, inputs: pages, directory: directory, rounds: rounds, encoder: encoder)) }
            if fixed || aa { exit(try FixedTrial.run(engines, candidate: aa ? .pair : .fixedPair, inputs: pages, rounds: rounds, encoder: encoder)) }
            if pair { exit(try PagePairTrial.run(engines, inputs: pages, rounds: rounds, encoder: encoder)) }
            if audit {
                let run = try engines.direct(pages)
                let reports = try SyntheticAudit.run(pages: pages, directory: directory, replies: run.replies)
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(reports) + Data([10]))
                exit(reports.allSatisfy { $0.measurement.accepted } ? 0 : 3)
            }
            var firstBaseline: [Reply]?
            var equivalent = true, accurate = true
            for round in 1...rounds {
                var runs = [Route: ComparisonRun]()
                for route in experiment.order(round: round) {
                    switch route {
                    case .http:
                        runs[route] = try await engines.http(pages)
                    case .direct:
                        let mode: WorkerMode = switch experiment {
                        case .profile: .profile
                        case .rows2: .rows2
                        case .standard, .controlled, .controlledXXS: .standard
                        }
                        runs[route] = try engines.direct(pages, mode: mode)
                    case .candidate:
                        runs[route] = try engines.direct(pages, mode: experiment == .controlledXXS ? .rows2XXS : .rows2)
                    }
                }
                for (index, page) in pages.enumerated() {
                    let result = try Comparison(round: round, experiment: experiment, index: index, frozen: page,
                                                runs: runs, firstBaseline: firstBaseline)
                    equivalent = equivalent && result.equivalent
                    accurate = accurate && result.accurate
                    try FileHandle.standardOutput.write(contentsOf: encoder.encode(result) + Data([10]))
                }
                if firstBaseline == nil { firstBaseline = runs[.http]?.replies }
            }
            exit(!equivalent ? 1 : accurate ? 0 : 3)
        } catch is MetalSampleError {
            FileHandle.standardError.write(Data("Unexpected Metal results. Check the worker build, model shapes and generation length.\n".utf8))
            exit(2)
        } catch {
            // Do not emit transport errors or parsing exceptions containing response text.
            FileHandle.standardError.write(Data("Comparison failed (\(type(of: error))). Check worker, runtime, models and corpus.\n".utf8))
            exit(2)
        }
    }
}
