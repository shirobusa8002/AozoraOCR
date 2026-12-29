import Foundation

@main struct VerifyOCR {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data("Usage: verify_ocr image.jpg [max-dimension] [--external] [--runtime directory] [--output directory]\n".utf8)); exit(2)
        }
        func option(_ name: String) -> String? {
            guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
            return args[index + 1]
        }
        var page = OCRPage(sourceURL: URL(fileURLWithPath: args[1]), order: 0)
        var settings = OCRSettings()
        if args.count > 2, let size = Int(args[2]), size > 0 { settings.maxImageDimension = size }
        settings.backend = args.contains("--external") ? .external : .embedded
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let runtime = option("--runtime").map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent(".build/inference/runtime")
        let engine = LocalInferenceEngine(runtimeDirectory: runtime)
        let clock = ContinuousClock()
        var exitStatus: Int32 = 0
        do {
            let start = clock.now
            if settings.backend == .embedded { _ = try await engine.ensureReady(configuration: LocalModelConfiguration.load()) }
            let loaded = clock.now
            let response = try await OCRService(engine: engine).recognize(page: page, settings: settings)
            let completed = clock.now
            guard let result = response.result else {
                throw LocalInferenceError.startup("Invalid OCR JSON: \(response.rawResponse)")
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
            if let output = option("--output") {
                let directory = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                page.result = result; page.rawResponse = response.rawResponse; page.status = .completed
                var project = BookProject(); project.settings = settings; project.pages = [page]
                try TextExporter.render(project: project, format: .aozora).write(to: directory.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
                try TextExporter.render(project: project, format: .markdown).write(to: directory.appendingPathComponent("result.md"), atomically: true, encoding: .utf8)
            }
            FileHandle.standardError.write(Data("Model load: \(start.duration(to: loaded)); OCR: \(loaded.duration(to: completed))\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exitStatus = 1
        }
        await engine.stop()
        exit(exitStatus)
    }
}
