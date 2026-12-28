import Foundation

@main struct VerifyOCR {
    static func main() async {
        guard CommandLine.arguments.count >= 2 else {
            FileHandle.standardError.write(Data("Usage: verify_ocr image.jpg [max-dimension]\n".utf8)); exit(2)
        }
        let page = OCRPage(sourceURL: URL(fileURLWithPath: CommandLine.arguments[1]), order: 0)
        var settings = OCRSettings()
        if CommandLine.arguments.count > 2, let size = Int(CommandLine.arguments[2]), size > 0 { settings.maxImageDimension = size }
        do {
            let response = try await LMStudioClient().recognize(page: page, settings: settings)
            guard let result = response.result else {
                FileHandle.standardError.write(Data("Invalid OCR JSON: \(response.rawResponse)\n".utf8)); exit(1)
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1)
        }
    }
}
