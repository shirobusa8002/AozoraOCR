import Foundation

@main struct VerifyOCR {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data("Usage: verify_ocr image.jpg [max-dimension] [--external] [--runtime directory] [--output directory] [--repeat count]\n".utf8)); exit(2)
        }
        func option(_ name: String) -> String? {
            guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
            return args[index + 1]
        }
        let repetitions = Int(option("--repeat") ?? "1") ?? 0
        guard (1...100).contains(repetitions) else {
            FileHandle.standardError.write(Data("--repeat must be between 1 and 100\n".utf8)); exit(2)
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
            var project = BookProject(); project.settings = settings
            let output = option("--output").map { URL(fileURLWithPath: $0) }
            if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
            let store = try output.map { try ProjectStore(url: $0.appendingPathComponent("result.aozoraocr"), create: true) }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            for index in 0..<repetitions {
                let pageStart = clock.now
                let response = try await OCRService(engine: engine).recognize(page: page, settings: settings)
                guard let result = response.result else { throw LocalInferenceError.startup("Invalid OCR JSON: \(response.rawResponse)") }
                page.id = UUID(); page.order = index
                page.result = result; page.rawResponse = response.rawResponse; page.status = .completed
                project.pages.append(page)
                try store?.save(project)
                if let store, try store.load(BookProject.self) != project { throw LocalInferenceError.startup("Project round-trip mismatch") }
                if let output {
                    try TextExporter.render(project: project, format: .aozora).write(to: output.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
                    try TextExporter.render(project: project, format: .markdown).write(to: output.appendingPathComponent("result.md"), atomically: true, encoding: .utf8)
                }
                FileHandle.standardError.write(Data("Page \(index + 1)/\(repetitions): \(pageStart.duration(to: clock.now))\n".utf8))
                if index == repetitions - 1 { print(String(decoding: try encoder.encode(result), as: UTF8.self)) }
            }
            FileHandle.standardError.write(Data("Model load: \(start.duration(to: loaded)); OCR total: \(loaded.duration(to: clock.now))\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exitStatus = 1
        }
        await engine.stop()
        exit(exitStatus)
    }
}
