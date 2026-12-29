import Foundation

enum ExportFormat: Sendable { case aozora, markdown }
struct TextExporter {
    static func render(project: BookProject, format: ExportFormat) -> String {
        var output: [String] = []
        if !project.title.isEmpty { output.append(format == .markdown ? "# \(project.title)" : project.title) }
        if !project.author.isEmpty { output.append(project.author) }
        var previous: OCRResult?
        var previousPage: OCRPage?
        for page in project.pages.sorted(by: { $0.order < $1.order }) where page.status != .excluded {
            guard let result = page.result else { previous = nil; previousPage = nil; continue }
            for restored in page.heldTexts + page.restoredTexts { output.append(format == .markdown ? markdownEmphasis(markdownRuby(restored)) : restored) }
            for (index, block) in result.blocks.enumerated() {
                let text = format == .markdown ? markdownEmphasis(markdownRuby(block.text)) : block.text
                let formatted: String
                switch (format, block.type) {
                case (.aozora, .heading): formatted = "［＃大見出し］\(text)［＃大見出し終わり］"
                case (.aozora, .subheading): formatted = "［＃中見出し］\(text)［＃中見出し終わり］"
                case (.markdown, .heading): formatted = "## \(text)"
                case (.markdown, .subheading): formatted = "### \(text)"
                default: formatted = text
                }
                let previousBlock = previous?.blocks.last
                let endsSentence = previousBlock?.text.last.map { "。！？!?」』".contains($0) } ?? true
                let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let independentDialogue = (trimmed.first == "「" && trimmed.last == "」") || (trimmed.first == "『" && trimmed.last == "』")
                let join = index == 0 && previous?.continuesToNextPage == true && result.continuesFromPreviousPage && previousPage != nil && previousBlock?.type != .heading && previousBlock?.type != .subheading && !endsSentence && page.heldTexts.isEmpty && page.restoredTexts.isEmpty && block.type != .heading && block.type != .subheading && !text.hasPrefix("　") && !independentDialogue && !output.isEmpty
                if join { output[output.count - 1] += formatted } else { output.append(formatted) }
            }
            previous = result; previousPage = page
        }
        return output.joined(separator: format == .aozora ? "\n" : "\n\n") + (output.isEmpty ? "" : "\n")
    }
    private static func markdownRuby(_ input: String) -> String {
        // Match complete existing ruby elements and HTML tags first so they stay intact.
        // Explicit Aozora ruby takes priority over the implicit Han-only form.
        let pattern = "(?is:<ruby\\b[^>]*>.*?</ruby\\s*>)|<[^>]*>|｜([^《｜\\n<>]+)《([^》\\n<>]+)》|([\\p{Han}]+)《([^》\\n<>]+)》"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        var output = input
        for match in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)).reversed() {
            let baseRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 3)
            let readingRange = match.range(at: 2).location != NSNotFound ? match.range(at: 2) : match.range(at: 4)
            guard baseRange.location != NSNotFound, readingRange.location != NSNotFound, let range = Range(match.range, in: output) else { continue }
            let base = escape(ns.substring(with: baseRange))
            let reading = escape(ns.substring(with: readingRange))
            output.replaceSubrange(range, with: "<ruby>\(base)<rt>\(reading)</rt></ruby>")
        }
        return output
    }
    private static func markdownEmphasis(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "([^\\n]+?)［＃「([^」]+)」に傍点］") else { return input }
        let ns = input as NSString
        var output = input
        for match in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)).reversed() {
            let before = ns.substring(with: match.range(at: 1))
            let target = ns.substring(with: match.range(at: 2))
            guard before.hasSuffix(target), let range = Range(match.range, in: output) else { continue }
            let prefix = String(before.dropLast(target.count))
            output.replaceSubrange(range, with: prefix + "<span style=\"text-emphasis: sesame\">" + escape(target) + "</span>")
        }
        return output
    }
    private static func escape(_ value: String) -> String { value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
}
