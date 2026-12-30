import AppKit
import Foundation
import Testing
@testable import AozoraOCR

struct IllustrationTests {
    @Test func legacySnapshotAndRoundTrip() throws {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "校正本文")])
        let bytes = try JSONEncoder().encode(BookProject(pages: [page]))
        var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var pages = try #require(json["pages"] as? [[String: Any]])
        pages[0].removeValue(forKey: "illustrationState")
        json["pages"] = pages
        let old = try JSONDecoder().decode(BookProject.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.pages[0].illustrations.isEmpty)
        page.illustrationState = IllustrationState(isManual: true, items: [.make(page: page, beforeBlock: 1, description: "図")])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try ProjectStore(url: url, create: true)
        let project = BookProject(pages: [page])
        try store.save(project)
        #expect(try store.load(BookProject.self) == project)
    }

    @Test func automaticRegistrationIsStableAndManualRemovalPersists() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        let region = OCRIllustration(x: 0.1, y: 0.2, width: 0.5, height: 0.4, beforeBlock: 1, description: "挿絵")
        let result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "本文")], illustrations: [region, region])
        page.registerIllustrations(from: result)
        #expect(page.illustrations.count == 1)
        let id = page.illustrations.first?.id
        page.registerIllustrations(from: result)
        #expect(page.illustrations.first?.id == id)
        page.illustrationState = IllustrationState(isManual: true)
        page.registerIllustrations(from: result)
        #expect(page.illustrations.isEmpty)
        #expect(page.illustrationState?.isManual == true)
    }

    @Test func fullPageFallbackAndInvalidRegions() {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        page.registerIllustrations(from: OCRResult(pageType: .illustration))
        #expect(page.illustrations.count == 1)
        page.registerIllustrations(from: OCRResult(pageType: .body, illustrations: [OCRIllustration(x: -1, y: 0, width: 2, height: 1, beforeBlock: 0, description: "")]))
        #expect(page.illustrations.isEmpty)
        #expect(page.reviewReasons.contains("illustration"))
    }
}

@MainActor
struct IllustrationIntegrationTests {
    @Test func openingEditorDoesNotConvertAutomaticDecisionToManual() throws {
        let model = ProjectViewModel()
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        page.registerIllustrations(from: OCRResult(pageType: .illustration))
        model.project.pages = [page]; model.selectedID = page.id
        model.updateIllustration(try #require(page.illustrations.first))
        #expect(model.project.pages[0].illustrationState?.isManual == false)
        #expect(model.project.pages[0].needsReview)
    }

    @Test func manualEditsAndRemovalPreserveText() throws {
        let model = ProjectViewModel()
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "校正本文")])
        page.isProofread = true
        model.project.pages = [page]; model.selectedID = page.id
        model.addIllustration(); model.addIllustration()
        #expect(model.project.pages[0].illustrations.count == 1)
        var item = try #require(model.project.pages[0].illustrations.first)
        item.rect = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.6)
        item.description = "図"; item.beforeBlock = 1
        model.updateIllustration(item)
        #expect(model.project.pages[0].illustrations.first == item)
        #expect(model.project.pages[0].isProofread)
        model.addIllustration()
        #expect(model.project.pages[0].illustrations.count == 2)
        model.moveIllustration(item.id, by: 1)
        #expect(model.project.pages[0].illustrations.last?.id == item.id)
        let other = try #require(model.project.pages[0].illustrations.first)
        model.removeIllustration(other.id)
        model.removeIllustration(item.id)
        #expect(model.project.pages[0].illustrations.isEmpty)
        #expect(model.project.pages[0].illustrationState?.isManual == true)
        #expect(model.project.pages[0].result == page.result)
    }

    @Test func reOCRPreservesManualSelectionAndProofreading() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: url) }
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "校正本文")])
        page.isProofread = true; page.status = .completed
        page.illustrationState = IllustrationState(isManual: true, items: [.make(page: page, beforeBlock: 1)])
        try ProjectStore(url: url, create: true).save(BookProject(pages: [page]))
        let model = ProjectViewModel(recognize: { _, _ in
            OCRResponse(result: OCRResult(pageType: .illustration), rawResponse: "image", needsReview: false)
        })
        model.open(url); model.retrySelected(); model.start(only: page.id)
        while model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages[0].illustrationState == page.illustrationState)
        #expect(model.project.pages[0].result?.blocks == page.result?.blocks)
        #expect(model.project.pages[0].isProofread)
        #expect(try ProjectStore(url: url).load(BookProject.self).pages[0].illustrationState == page.illustrationState)
    }

    @Test func mixedOCRRegistersWithoutReconstructingBoundaries() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: url) }
        let page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/scan.png"), order: 0)
        try ProjectStore(url: url, create: true).save(BookProject(pages: [page]))
        let model = ProjectViewModel(reconstruct: { _ in
            Issue.record("Illustration boundaries must remain aligned with OCR blocks")
            throw CocoaError(.fileReadUnknown)
        }, recognize: { _, _ in
            OCRResponse(result: OCRResult(pageType: .body, blocks: [TextBlock(type: .paragraph, text: "本文")], illustrations: [OCRIllustration(x: 0.2, y: 0.3, width: 0.5, height: 0.4, beforeBlock: 1, description: "図")]), rawResponse: "mixed", needsReview: false)
        })
        model.open(url); model.start()
        while model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages[0].illustrations.count == 1)
        #expect(model.project.pages[0].illustrations.first?.beforeBlock == 1)
        #expect(model.project.pages[0].isReviewTarget)
        #expect(model.project.pages[0].result?.blocks.first?.text == "本文")
    }
}

struct IllustrationExportTests {
    private func fixture() throws -> URL {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try #require(bitmap.representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try bytes.write(to: url)
        return url
    }
    @Test func exportImagesDimensionsRelativeReferencesAndOrder() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        var page = OCRPage(sourceURL: url, order: 1)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "前の本文"), TextBlock(type: .paragraph, text: "後の本文")])
        let image = Illustration.make(page: page, rect: CGRect(x: 0.25, y: 0, width: 0.5, height: 1), beforeBlock: 1, description: "挿絵")
        page.illustrationState = IllustrationState(isManual: true, items: [image])
        var fullPage = OCRPage(sourceURL: url, order: 0)
        fullPage.illustrationState = IllustrationState(items: [.make(page: fullPage)])
        var excluded = page; excluded.id = UUID(); excluded.status = .excluded
        let project = BookProject(pages: [page, excluded, fullPage])
        let files = try TextExporter.files(project: project, name: "book")
        #expect(files.count == 4)
        let text = String(decoding: try #require(files["book.txt"]), as: UTF8.self)
        #expect(text.contains("［＃挿絵（\(image.filename)、横100×縦100）入る］"))
        let before = try #require(text.range(of: "前の本文"))
        let middle = try #require(text.range(of: image.filename))
        let after = try #require(text.range(of: "後の本文"))
        #expect(before.lowerBound < middle.lowerBound && middle.lowerBound < after.lowerBound)
        #expect(text.hasPrefix("［＃挿絵（\(fullPage.illustrations[0].filename)"))
        let markdown = String(decoding: try #require(files["book.md"]), as: UTF8.self)
        #expect(markdown.contains("![挿絵](\(image.filename))"))
        let pngData = try #require(files[image.filename])
        let png = try #require(NSBitmapImageRep(data: pngData))
        #expect(png.pixelsWide == 100 && png.pixelsHigh == 100)
        let relocated = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: relocated) }
        try FileManager.default.createDirectory(at: relocated, withIntermediateDirectories: true)
        for (name, bytes) in files { try bytes.write(to: relocated.appendingPathComponent(name)) }
        #expect(FileManager.default.fileExists(atPath: relocated.appendingPathComponent(image.filename).path))
        #expect(try TextExporter.files(project: project, name: "book") == files)
    }

    @Test func transformIsFrozenAndMissingImageFailsExport() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        var page = OCRPage(sourceURL: url, order: 0)
        page.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1); page.rotation = 90
        let item = Illustration.make(page: page)
        page.illustrationState = IllustrationState(items: [item])
        let first = try IllustrationImage.png(page: page, item: item)
        page.crop = CGRect(x: 0, y: 0, width: 1, height: 1); page.rotation = 0
        #expect(try IllustrationImage.png(page: page, item: item).data == first.data)
        #expect(first.size == CGSize(width: 100, height: 100))
        page.sourceURL = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).png")
        #expect(throws: (any Error).self) { try TextExporter.files(project: BookProject(pages: [page]), name: "book") }
    }

    @Test func imagesBreakPageContinuationAndKeepSamePositionOrder() throws {
        var first = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/1.png"), order: 0)
        first.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "前")], continuesToNextPage: true)
        var second = OCRPage(sourceURL: first.sourceURL, order: 1)
        second.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "後")], continuesFromPreviousPage: true)
        let a = Illustration.make(page: second, description: "一"), b = Illustration.make(page: second, description: "二")
        second.illustrationState = IllustrationState(items: [a, b])
        let text = TextExporter.render(project: BookProject(pages: [first, second]), format: .aozora)
        #expect(text.hasPrefix("前\n［＃一"))
        let aRange = try #require(text.range(of: a.filename))
        let bRange = try #require(text.range(of: b.filename))
        #expect(aRange.lowerBound < bRange.lowerBound)
    }
}
