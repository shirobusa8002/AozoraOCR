import Foundation
@main struct VerifyRuntime {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            FileHandle.standardError.write(Data("Usage: verify_runtime baseline-directory candidate-directory [corpus-directory] [report-directory]\n".utf8)); exit(2)
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let corpusURL = args.count > 3 ? URL(fileURLWithPath: args[3]) : root.appendingPathComponent("AozoraOCR/Resources/RuntimeFixtures")
        let reports = args.count > 4 ? URL(fileURLWithPath: args[4]) : root.appendingPathComponent(".build/runtime-validation")
        do {
            let result = try await RuntimeRegressionRunner().run(baseline: RuntimeDescriptor.load(directory: URL(fileURLWithPath: args[1])),
                candidate: RuntimeDescriptor.load(directory: URL(fileURLWithPath: args[2]), origin: .installed),
                config: LocalModelConfiguration.load(), settings: OCRSettings(), corpus: RuntimeRegressionCorpus.load(directory: corpusURL),
                store: RuntimeValidationStore(directory: reports))
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
            exit(result.status == .passed ? 0 : 1)
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1)
        }
    }
}
