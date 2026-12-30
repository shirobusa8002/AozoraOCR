import Darwin
import Foundation

struct Comparison: Encodable {
    let round: Int
    let directFirst: Bool
    let page: Int
    let fixture: String
    let bodySHA256: String
    let prepareMS: Double
    let httpLoadMS, directLoadMS: Double
    let http, direct: Measurement
    let sameOutput: Bool
    let baselineStable: Bool?
}

@main
struct Compare {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        let arguments = CommandLine.arguments
        guard arguments.count == 5, let rounds = Int(arguments[4]), (1...100).contains(rounds) else {
            FileHandle.standardError.write(Data("Usage: compare-engine worker runtime corpus rounds\n".utf8))
            exit(2)
        }
        let worker = URL(fileURLWithPath: arguments[1])
        let runtime = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let directory = URL(fileURLWithPath: arguments[3], isDirectory: true)
        do {
            let manifest = try RuntimeManifest.load(from: runtime)
            try manifest.verifyFiles(in: runtime)
            guard manifest.commit == RuntimeManifest.bundledCommit else { throw OCRClientError.invalidResponse }
            var settings = OCRSettings()
            settings.model = InferenceConnection.modelAlias
            settings.retries = 0
            let corpus = try RuntimeRegressionCorpus.load(directory: directory)
            let pages = try corpus.fixtures.map { try FrozenPage(fixture: $0, directory: directory, settings: settings) }
            let engines = Backends(runtime: runtime, worker: worker, manifest: manifest,
                                   configuration: .load(), settings: settings)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            var firstBaseline: [Reply]?
            var equivalent = true, accurate = true
            for round in 1...rounds {
                let directFirst = round.isMultiple(of: 2)
                let http: ComparisonRun, direct: ComparisonRun
                if directFirst {
                    direct = try engines.direct(pages)
                    http = try await engines.http(pages)
                } else {
                    http = try await engines.http(pages)
                    direct = try engines.direct(pages)
                }
                for (index, page) in pages.enumerated() {
                    let a = http.replies[index], b = direct.replies[index]
                    let result = Comparison(round: round, directFirst: directFirst, page: index + 1,
                                            fixture: page.fixture.id, bodySHA256: page.digest, prepareMS: page.prepareMS,
                                            httpLoadMS: http.loadMS, directLoadMS: direct.loadMS,
                                            http: Measurement(a, fixture: page.fixture), direct: Measurement(b, fixture: page.fixture),
                                            sameOutput: a.matches(b), baselineStable: firstBaseline?[index].matches(a))
                    equivalent = equivalent && result.sameOutput && result.baselineStable != false
                    accurate = accurate && result.http.accepted && result.direct.accepted
                    try FileHandle.standardOutput.write(contentsOf: encoder.encode(result) + Data([10]))
                }
                if firstBaseline == nil { firstBaseline = http.replies }
            }
            exit(!equivalent ? 1 : accurate ? 0 : 3)
        } catch {
            // Do not emit transport errors or parsing exceptions containing response text.
            FileHandle.standardError.write(Data("Comparison failed (\(type(of: error))). Check worker, runtime, models and corpus.\n".utf8))
            exit(2)
        }
    }
}
