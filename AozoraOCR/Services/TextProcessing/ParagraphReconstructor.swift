import Foundation
import CoreGraphics
import ImageIO

struct ParagraphReconstruction: Sendable {
    var result: OCRResult
    var changed: Bool
    var needsReview: Bool
    var diagnostics: [String]
}
enum ParagraphReconstructionError: LocalizedError {
    case noResult, imageUnreadable
    var errorDescription: String? { switch self { case .noResult: "OCR結果がありません。"; case .imageUnreadable: "画像を解析できません。" } }
}
/// Uses page geometry only to locate existing text boundaries; it never invents text.
struct ParagraphReconstructor: Sendable {
    private struct Column { var x: Int; var top: Int; var bottom: Int }
    private struct Token { var raw: String; var visible: Int; var character: Character? }
    static func reconstruct(page: OCRPage) throws -> ParagraphReconstruction {
        guard let original = page.result else { throw ParagraphReconstructionError.noResult }
        guard original.pageType == .body, !original.blocks.isEmpty, original.blocks.allSatisfy({ $0.type == .paragraph || $0.type == .dialogue }) else {
            return ParagraphReconstruction(result: original, changed: false, needsReview: false, diagnostics: ["本文以外のページは変更しません。"])
        }
        var settings = OCRSettings(); settings.maxImageDimension = 1800
        let data = try ImageProcessor().prepareImage(page: page, settings: settings)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ParagraphReconstructionError.imageUnreadable }
        let width = image.width, height = image.height
        guard width > 50, height > 50 else { throw ParagraphReconstructionError.imageUnreadable }
        var pixels = [UInt8](repeating: 255, count: width * height)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw ParagraphReconstructionError.imageUnreadable }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var xInk = [Int](repeating: 0, count: width)
        for y in 0..<height { for x in 0..<width where pixels[y * width + x] < 180 { xInk[x] += 1 } }
        let threshold = max(3, Int(Double(height) * 0.018))
        let minWidth = max(4, Int(Double(height) * 0.013))
        var runs: [(Int, Int)] = []; var start: Int?
        for x in 0...width {
            let active = x < width && xInk[x] > threshold
            if active && start == nil { start = x }
            if !active, let first = start { if x - first >= minWidth { runs.append((first, x)) }; start = nil }
        }
        runs.reverse()
        guard runs.count >= 3 else { return unchanged(original, "縦列を十分に検出できません。") }
        let positions = runs.map { ($0.0 + $0.1) / 2 }
        let gaps = zip(positions, positions.dropFirst()).map(-).filter { $0 > minWidth }
        guard !gaps.isEmpty else { return unchanged(original, "縦列の間隔を推定できません。") }
        let spacing = median(gaps)
        guard spacing > minWidth, spacing < width / 3 else { return unchanged(original, "縦列の間隔が不安定です。") }
        var centers: [Int] = []
        for (index, position) in positions.enumerated() {
            if index > 0 {
                let gap = positions[index - 1] - position
                let steps = Int((Double(gap) / Double(spacing)).rounded())
                if steps > 1 && steps <= 4 { for step in 1..<steps { centers.append(positions[index - 1] - spacing * step) } }
            }
            centers.append(position)
        }
        var columns: [Column] = []; var rowProfiles: [[Int]] = []
        for center in centers {
            let half = max(2, minWidth / 2); let left = max(0, center - half); let right = min(width, center + half + 1)
            var rows = [Int](repeating: 0, count: height)
            for y in 0..<height { for x in left..<right where pixels[y * width + x] < 180 { rows[y] += 1 } }
            let occupied = rows.indices.filter { rows[$0] >= 2 }
            guard let first = occupied.first, let last = occupied.last else { return unchanged(original, "短い縦列を確認できません。") }
            columns.append(Column(x: center, top: first, bottom: last)); rowProfiles.append(rows)
        }
        var pitches: [Int] = []
        let minPitch = max(6, Int(Double(height) * 0.016)), maxPitch = max(7, Int(Double(height) * 0.034))
        for rows in rowProfiles where rows.filter({ $0 > 0 }).count > height / 8 {
            let mean = Double(rows.reduce(0,+)) / Double(height)
            if let best = (minPitch...maxPitch).max(by: { a, b in
                func score(_ lag: Int) -> Double { (0..<(height-lag)).reduce(0.0) { $0 + (Double(rows[$1]) - mean) * (Double(rows[$1 + lag]) - mean) } }
                return score(a) < score(b)
            }) { pitches.append(best) }
        }
        guard pitches.count >= 2 else { return unchanged(original, "文字間隔を推定できません。") }
        let pitch = median(pitches)
        let baseline = columns.map(\.top).sorted()[max(0, columns.count / 5 - 1)]
        let tokens = tokenize(original.blocks.map(\.text).joined())
        let visibleTotal = tokens.reduce(0) { $0 + $1.visible }
        let counts = columns.map { max(1, Int((Double($0.bottom - $0.top) / Double(pitch)).rounded())) }
        let estimated = counts.reduce(0,+)
        guard abs(estimated - visibleTotal) <= max(8, visibleTotal / 12) else { return unchanged(original, "画像とOCR文字数が一致しません（画像約\(estimated)、OCR \(visibleTotal)）。") }
        var breaks: [Int] = []; var cumulative = 0
        for index in columns.indices.dropLast() {
            cumulative += counts[index]
            let next = columns[index + 1]
            guard next.top - baseline > Int(Double(pitch) * 0.55) else { continue }
            let tolerance = max(5, (index + 1) / 2 + 3)
            let candidates = tokenBoundaries(tokens).filter { boundary in
                boundary.position > (breaks.last ?? 0) && abs(boundary.visible - cumulative) <= tolerance && boundary.terminal
            }
            guard let closest = candidates.min(by: { abs($0.visible - cumulative) < abs($1.visible - cumulative) }) else { return unchanged(original, "列頭の字下げと句読点を対応付けられません。") }
            breaks.append(closest.position)
        }
        let boundaries = [0] + breaks + [tokens.count]
        var rebuilt: [TextBlock] = []
        for index in 0..<(boundaries.count - 1) {
            let range = boundaries[index]..<boundaries[index + 1]
            guard !range.isEmpty else { continue }
            var text = tokens[range].map(\.raw).joined()
            let isDialogue = text.hasPrefix("「") || text.hasPrefix("『")
            let indent: Bool
            if index == 0 { indent = columns[0].top - baseline > Int(Double(pitch) * 0.55) }
            else { indent = true }
            if indent && !isDialogue && !text.hasPrefix("　") && !text.hasPrefix(" ") { text = "　" + text }
            rebuilt.append(TextBlock(type: isDialogue ? .dialogue : .paragraph, text: text))
        }
        var result = original; result.blocks = rebuilt
        return ParagraphReconstruction(result: result, changed: original.blocks.map(\.text) != rebuilt.map(\.text) || original.blocks.map(\.type) != rebuilt.map(\.type), needsReview: false, diagnostics: ["縦列\(columns.count)、文字間隔約\(pitch)px、段落\(rebuilt.count)"])
    }
    private static func unchanged(_ result: OCRResult, _ reason: String) -> ParagraphReconstruction { ParagraphReconstruction(result: result, changed: false, needsReview: true, diagnostics: [reason]) }
    private static func median(_ values: [Int]) -> Int { let sorted = values.sorted(); return sorted[sorted.count / 2] }
    private static func tokenize(_ text: String) -> [Token] {
        let regex = try! NSRegularExpression(pattern: "｜([^《｜\\n]+)《([^》\\n]+)》|([\\p{Han}]+)《([^》\\n]+)》")
        let ns = text as NSString; let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var tokens: [Token] = []; var offset = 0
        func appendPlain(_ value: String) { for ch in value { tokens.append(Token(raw: String(ch), visible: ch.isWhitespace ? 0 : 1, character: ch)) } }
        for match in matches {
            appendPlain(ns.substring(with: NSRange(location: offset, length: match.range.location - offset)))
            let base = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 3)
            tokens.append(Token(raw: ns.substring(with: match.range), visible: ns.substring(with: base).count, character: nil)); offset = NSMaxRange(match.range)
        }
        appendPlain(ns.substring(from: offset)); return tokens
    }
    private struct Boundary { var position: Int; var visible: Int; var terminal: Bool }
    private static func tokenBoundaries(_ tokens: [Token]) -> [Boundary] {
        var visible = 0; var result: [Boundary] = []
        for (index, token) in tokens.enumerated() {
            visible += token.visible
            let terminal = token.character.map { "。！？!?」』".contains($0) } ?? false
            result.append(Boundary(position: index + 1, visible: visible, terminal: terminal))
        }
        return result
    }
}
