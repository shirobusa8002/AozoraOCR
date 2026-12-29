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
    private struct Column { var x: Int; var top: Int; var bottom: Int; var gapBefore: Bool }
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
        var columns: [Column] = []; var rowProfiles: [[Int]] = []; var emptyGap = false
        for center in centers {
            let half = max(2, minWidth / 2); let left = max(0, center - half); let right = min(width, center + half + 1)
            var rows = [Int](repeating: 0, count: height)
            for y in 0..<height { for x in left..<right where pixels[y * width + x] < 180 { rows[y] += 1 } }
            let occupied = rows.indices.filter { rows[$0] >= 2 }
            guard let first = occupied.first, let last = occupied.last else { emptyGap = true; continue }
            columns.append(Column(x: center, top: first, bottom: last, gapBefore: emptyGap)); emptyGap = false; rowProfiles.append(rows)
        }
        var pitches: [Int] = []
        let minPitch = max(6, Int(Double(height) * 0.016)), maxPitch = max(7, Int(Double(height) * 0.034))
        for rows in rowProfiles where rows.filter({ $0 > 0 }).count > height / 8 {
            let mean = Double(rows.reduce(0,+)) / Double(height)
            let scores = (minPitch...maxPitch).map { lag in
                (lag: lag, score: (0..<(height - lag)).reduce(0.0) { $0 + (Double(rows[$1]) - mean) * (Double(rows[$1 + lag]) - mean) })
            }
            if let best = scores.max(by: { $0.score < $1.score }) { pitches.append(best.lag) }
        }
        guard pitches.count >= 2 else { return unchanged(original, "文字間隔を推定できません。") }
        let pitch = median(pitches)
        let baseline = columns.map(\.top).sorted()[max(0, columns.count / 5 - 1)]
        let blockTokens = original.blocks.map { tokenize($0.text) }
        let tokens = blockTokens.flatMap { $0 }
        var existing: [Int] = []; var count = 0
        for part in blockTokens.dropLast() { count += part.count; existing.append(count) }
        let visibleTotal = tokens.reduce(0) { $0 + $1.visible }
        var counts = columns.map { max(1, Int((Double($0.bottom - $0.top) / Double(pitch)).rounded())) }
        let estimated = counts.reduce(0,+)
        guard abs(estimated - visibleTotal) <= max(8, visibleTotal / 12) else { return unchanged(original, "画像とOCR文字数が一致しません（画像約\(estimated)、OCR \(visibleTotal)）。") }
        let allBoundaries = tokenBoundaries(tokens, blockStarts: Set(existing))
        let maximumBottom = columns.map(\.bottom).max() ?? 0
        var geometric: [Int: Bool] = [:]; var cumulative = 0; var lastGeometric = 0; var ambiguousCount = 0
        for index in columns.indices.dropLast() {
            cumulative += counts[index]
            let next = columns[index + 1]
            let shortPrevious = columns[index].bottom < maximumBottom - pitch * 3
            let indented = next.top - baseline > Int(Double(pitch) * 0.55)
            let partialIndent = shortPrevious && next.top - baseline >= Int(Double(pitch) * 0.4)
            guard indented || partialIndent || next.gapBefore else { continue }
            let tolerance = max(8, index + 5)
            let candidates = allBoundaries.filter { boundary in
                boundary.position > lastGeometric && abs(boundary.visible - cumulative) <= tolerance && boundary.terminal
            }
            let ranked = candidates.sorted { abs($0.visible - cumulative) < abs($1.visible - cumulative) }
            guard let closest = ranked.first else { continue }
            if ranked.count > 1 {
                let firstDistance = abs(ranked[0].visible - cumulative)
                let secondDistance = abs(ranked[1].visible - cumulative)
                if secondDistance - firstDistance <= 1 { ambiguousCount += 1 }
            }
            // Existing OCR boundaries within the geometric window are stronger evidence
            // than an earlier sentence ending within the same paragraph.
            let originalCandidate = ranked.first { existing.contains($0.position) }
            let position = originalCandidate?.position ?? closest.position
            if let originalCandidate, abs(originalCandidate.visible - cumulative) > abs(closest.visible - cumulative) + 1 { ambiguousCount += 1 }
            if position > lastGeometric {
                geometric[position] = indented || next.gapBefore; lastGeometric = position
                // A full vertical column may consist only of repeated ellipsis marks.
                // OCR often compresses those marks, so use the existing dialogue block
                // as a local length anchor without changing its characters.
                if index + 2 < columns.count, let blockIndex = existing.firstIndex(of: position).map({ $0 + 1 }), blockIndex < original.blocks.count {
                    let block = original.blocks[blockIndex]
                    let marks = block.text.filter { !$0.isWhitespace && $0 != "「" && $0 != "」" && $0 != "『" && $0 != "』" }
                    let endsBeforeNext = columns[index + 2].top - baseline >= Int(Double(pitch) * 0.4)
                    let visible = blockTokens[blockIndex].reduce(0) { $0 + $1.visible }
                    if block.type == .dialogue, !marks.isEmpty, marks.allSatisfy({ "…‥・.".contains($0) }), endsBeforeNext, visible > 0, counts[index + 1] > visible * 2 {
                        counts[index + 1] = visible
                        ambiguousCount += 1
                    }
                }
            }
        }
        let boundaries = ([0] + Array(Set(existing + Array(geometric.keys))).sorted() + [tokens.count])
        var rebuilt: [TextBlock] = []
        for index in 0..<(boundaries.count - 1) {
            let range = boundaries[index]..<boundaries[index + 1]
            guard !range.isEmpty else { continue }
            var text = tokens[range].map(\.raw).joined()
            let trimmed = text.drop(while: { $0 == "　" || $0 == " " })
            let originalIndex = existing.filter { $0 <= range.lowerBound }.count
            let originalType = original.blocks[min(originalIndex, original.blocks.count - 1)].type
            let isDialogue = trimmed.hasPrefix("「") || trimmed.hasPrefix("『") || originalType == .dialogue
            let indent = index == 0 ? columns[0].top - baseline > Int(Double(pitch) * 0.55) : (geometric[boundaries[index]] ?? false)
            if indent && !isDialogue && !text.hasPrefix("　") {
                if text.hasPrefix(" ") && !text.hasPrefix("  ") { text = "　" + text.dropFirst() }
                else if !text.hasPrefix(" ") { text = "　" + text }
            }
            let type = isDialogue ? BlockType.dialogue : originalType
            rebuilt.append(TextBlock(type: type, text: text))
        }
        var result = original
        let sameBlocks = original.blocks.map(\.text) == rebuilt.map(\.text) && original.blocks.map(\.type) == rebuilt.map(\.type)
        if !sameBlocks { result.blocks = rebuilt }
        var suspiciousExisting = 0
        for index in existing.indices {
            let position = existing[index]
            guard geometric[position] == nil, original.blocks[index].type == .paragraph, original.blocks[index + 1].type == .paragraph else { continue }
            let previous = original.blocks[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let next = original.blocks[index + 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let unfinished = previous.last.map { !"。！？!?」』".contains($0) } ?? false
            let particleStart = next.count >= 2 && "にをがでへと".contains(next.first!) && next.dropFirst().first == "、"
            if unfinished || particleStart { suspiciousExisting += 1 }
        }
        var review = ambiguousCount > 0 || suspiciousExisting > 0
        let hasDistinctIndentGroup = columns.contains { $0.top - baseline > Int(Double(pitch) * 0.55) }
        if hasDistinctIndentGroup, columns[0].top - baseline <= Int(Double(pitch) * 0.4), let first = rebuilt.first, first.type == .paragraph, !first.text.hasPrefix("　"), !original.continuesFromPreviousPage {
            result.continuesFromPreviousPage = true; review = true
        }
        if let first = rebuilt.first, first.type == .dialogue, first.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("「"), result.continuesFromPreviousPage {
            result.continuesFromPreviousPage = false; review = true
        }
        if let last = rebuilt.last, last.type == .dialogue, last.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("」"), result.continuesToNextPage {
            result.continuesToNextPage = false; review = true
        }
        let changed = result != original
        let continuationChanged = result.continuesFromPreviousPage != original.continuesFromPreviousPage || result.continuesToNextPage != original.continuesToNextPage
        return ParagraphReconstruction(result: result, changed: changed, needsReview: review, diagnostics: ["縦列\(columns.count)、文字間隔約\(pitch)px、段落\(rebuilt.count)"] + (ambiguousCount > 0 ? ["候補が近い段落境界\(ambiguousCount)か所を確認してください。"] : []) + (suspiciousExisting > 0 ? ["文の途中に見える既存境界\(suspiciousExisting)か所を確認してください。"] : []) + (continuationChanged ? ["ページ境界の継続判定を確認してください。"] : []))
    }
    private static func unchanged(_ result: OCRResult, _ reason: String) -> ParagraphReconstruction { ParagraphReconstruction(result: result, changed: false, needsReview: true, diagnostics: [reason]) }
    private static func median(_ values: [Int]) -> Int { let sorted = values.sorted(); return sorted[sorted.count / 2] }
    private static func tokenize(_ text: String) -> [Token] {
        let regex = try! NSRegularExpression(pattern: "｜([^《｜\\n]+)《([^》\\n]+)》|([\\p{Han}]+)《([^》\\n]+)》|［＃[^］\\n]*］")
        let ns = text as NSString; let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var tokens: [Token] = []; var offset = 0
        func appendPlain(_ value: String) { for ch in value { tokens.append(Token(raw: String(ch), visible: ch.isWhitespace ? 0 : 1, character: ch)) } }
        for match in matches {
            appendPlain(ns.substring(with: NSRange(location: offset, length: match.range.location - offset)))
            let base = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 3)
            let visible = base.location == NSNotFound ? 0 : ns.substring(with: base).count
            tokens.append(Token(raw: ns.substring(with: match.range), visible: visible, character: nil)); offset = NSMaxRange(match.range)
        }
        appendPlain(ns.substring(from: offset)); return tokens
    }
    private struct Boundary { var position: Int; var visible: Int; var terminal: Bool }
    private static func tokenBoundaries(_ tokens: [Token], blockStarts: Set<Int>) -> [Boundary] {
        var visible = 0; var result: [Boundary] = []; var quoteDepth = 0
        var quoteStartsParagraph = false; var previousCharacter: Character?; var deferredTerminal = false
        for (index, token) in tokens.enumerated() {
            visible += token.visible
            if let character = token.character {
                if character == "「" || character == "『" || character == "（" || character == "(" {
                    if quoteDepth == 0 { quoteStartsParagraph = (character == "「" || character == "『") && (blockStarts.contains(index) || previousCharacter == nil || "。！？!?」』".contains(previousCharacter!)) }
                    quoteDepth += 1
                }
                if character == "」" || character == "』" || character == "）" || character == ")" { quoteDepth = max(0, quoteDepth - 1) }
                let isClosingQuote = character == "」" || character == "』"
                let terminal = quoteDepth == 0 && ("。！？!?".contains(character) || (isClosingQuote && quoteStartsParagraph))
                let followedByAnnotation = index + 1 < tokens.count && tokens[index + 1].raw.hasPrefix("［＃")
                deferredTerminal = terminal && followedByAnnotation
                result.append(Boundary(position: index + 1, visible: visible, terminal: terminal && !followedByAnnotation))
                if !character.isWhitespace { previousCharacter = character }
            } else {
                let isAnnotation = token.raw.hasPrefix("［＃")
                let moreAnnotations = index + 1 < tokens.count && tokens[index + 1].raw.hasPrefix("［＃")
                result.append(Boundary(position: index + 1, visible: visible, terminal: isAnnotation && deferredTerminal && !moreAnnotations))
                if !isAnnotation || !moreAnnotations { deferredTerminal = false }
            }
        }
        return result
    }
}
