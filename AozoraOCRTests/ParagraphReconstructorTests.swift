import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import AozoraOCR

struct ParagraphReconstructorTests {
    /// A synthetic six-column grid. The dark marks are layout evidence, not OCR text.
    private func fixture(allIndented: Bool = false, extraIndented: Set<Int> = []) throws -> URL {
        let width = 640, height = 800
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for column in 0..<6 {
            let top = 40 + (allIndented || extraIndented.contains(column) || [0, 1, 3, 5].contains(column) ? 24 : 0)
            for row in 0..<12 { context.fill(CGRect(x: 500 - column * 55, y: height - top - row * 24 - 18, width: 18, height: 18)) }
        }
        let image = try #require(context.makeImage())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }
    private func page(_ url: URL, blocks: [TextBlock]) -> OCRPage {
        var page = OCRPage(sourceURL: url, order: 0)
        page.result = OCRResult(pageType: .body, blocks: blocks)
        return page
    }
    @Test func preservesRubyAnnotationsAndInlineQuotes() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let first = "｜文《ぶん》" + String(repeating: "文", count: 10) + "。［＃「文」に傍点］"
        let inline = "文文文「文」" + String(repeating: "文", count: 5) + "。"
        let line = String(repeating: "文", count: 11) + "。"
        let input = first + inline + line + line + line + line
        var page = page(url, blocks: [TextBlock(type: .paragraph, text: input)])
        let output = try ParagraphReconstructor.reconstruct(page: page)
        #expect(output.result.blocks.count == 4)
        #expect(output.result.blocks[0].text.hasSuffix("。［＃「文」に傍点］"))
        #expect(output.result.blocks[1].text.contains("文文文「文」文"))
        #expect(output.result.blocks.map(\.text).joined().replacingOccurrences(of: "　", with: "") == input)
        page.result = output.result
        let again = try ParagraphReconstructor.reconstruct(page: page)
        #expect(!again.changed)
        #expect(again.result == output.result)
    }
    @Test func dialogueContinuationIsNeverIndented() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let text = String(repeating: "文", count: 11) + "。"
        let input = page(url, blocks: [TextBlock(type: .dialogue, text: String(repeating: text, count: 6))])
        let output = try ParagraphReconstructor.reconstruct(page: input)
        #expect(output.result.blocks.allSatisfy { $0.type == .dialogue && !$0.text.hasPrefix("　") })
        #expect(output.result.blocks.map(\.text).joined() == input.result?.blocks.first?.text)
    }
    @Test func onlyOneLeadingAsciiSpaceIsNormalized() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let line = String(repeating: "文", count: 11) + "。"
        let single = try ParagraphReconstructor.reconstruct(page: page(url, blocks: [TextBlock(type: .paragraph, text: " " + String(repeating: line, count: 6))]))
        #expect(single.result.blocks.first?.text.hasPrefix("　") == true)
        let multiple = try ParagraphReconstructor.reconstruct(page: page(url, blocks: [TextBlock(type: .paragraph, text: "  " + String(repeating: line, count: 6))]))
        #expect(multiple.result.blocks.first?.text.hasPrefix("  ") == true)
    }
    @Test func compressedEllipsisDialoguePreservesTextAndRequiresReview() throws {
        let url = try fixture(extraIndented: [2]); defer { try? FileManager.default.removeItem(at: url) }
        let line = String(repeating: "文", count: 11) + "。"
        let blocks = [TextBlock(type: .paragraph, text: line), TextBlock(type: .dialogue, text: "「……」"), TextBlock(type: .paragraph, text: String(repeating: line, count: 4))]
        let output = try ParagraphReconstructor.reconstruct(page: page(url, blocks: blocks))
        #expect(output.needsReview)
        #expect(output.result.blocks.contains { $0.type == .dialogue && $0.text == "「……」" })
        #expect(output.result.blocks.map(\.text).joined().replacingOccurrences(of: "　", with: "") == blocks.map(\.text).joined())
    }
    @Test func closedDialoguePageFlagsContinuationForReview() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let text = "「" + String(repeating: "文", count: 70) + "」"
        var input = page(url, blocks: [TextBlock(type: .dialogue, text: text)])
        input.result?.continuesFromPreviousPage = true
        input.result?.continuesToNextPage = true
        let output = try ParagraphReconstructor.reconstruct(page: input)
        #expect(output.needsReview)
        #expect(!output.result.continuesFromPreviousPage)
        #expect(!output.result.continuesToNextPage)
    }
    @Test func existingBoundaryBeatsEarlierSentenceEnding() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let original = String(repeating: "文", count: 10) + "。" + String(repeating: "文", count: 6) + "。"
        let input = page(url, blocks: [TextBlock(type: .paragraph, text: original), TextBlock(type: .paragraph, text: String(repeating: "文", count: 54))])
        let output = try ParagraphReconstructor.reconstruct(page: input)
        #expect(output.result.blocks.first?.text == "　" + original)
        #expect(output.needsReview)
    }
    @Test func unsupportedParticleBoundaryIsPreservedAndFlagged() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let first = String(repeating: "文", count: 23) + "。"
        let second = "に、" + String(repeating: "文", count: 46)
        let input = page(url, blocks: [TextBlock(type: .paragraph, text: first), TextBlock(type: .paragraph, text: second)])
        let output = try ParagraphReconstructor.reconstruct(page: input)
        #expect(output.result.blocks.contains { $0.text.hasPrefix("に、") })
        #expect(output.needsReview)
        #expect(output.diagnostics.contains { $0.contains("既存境界") })
    }
    @Test func equallyPlausibleBoundariesRequireReview() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let text = String(repeating: "文", count: 10) + "。文。" + String(repeating: "文", count: 59)
        let input = page(url, blocks: [TextBlock(type: .paragraph, text: text)])
        let output = try ParagraphReconstructor.reconstruct(page: input)
        #expect(output.needsReview)
        #expect(output.diagnostics.contains { $0.contains("段落境界") })
        #expect(output.result.blocks.map(\.text).joined().replacingOccurrences(of: "　", with: "") == text)
    }
    @Test func uniformColumnStartsDoNotImplyContinuation() throws {
        let url = try fixture(allIndented: true); defer { try? FileManager.default.removeItem(at: url) }
        let line = String(repeating: "文", count: 11) + "。"
        let input = page(url, blocks: [TextBlock(type: .paragraph, text: String(repeating: line, count: 6))])
        let output = try ParagraphReconstructor.reconstruct(page: input)
        #expect(!output.result.continuesFromPreviousPage)
    }
    @Test func headingIsReturnedUnchangedWithoutImageAccess() throws {
        let original = page(URL(fileURLWithPath: "/nonexistent"), blocks: [TextBlock(type: .heading, text: "章の見出し")])
        let output = try ParagraphReconstructor.reconstruct(page: original)
        #expect(output.result == original.result)
        #expect(!output.changed)
    }
}
