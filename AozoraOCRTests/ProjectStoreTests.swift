import Foundation
import Testing
@testable import AozoraOCR

struct ProjectStoreTests {
    @Test func roundTripAndResume() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try ProjectStore(url: url, create: true)
        var project = BookProject(title: "書名", author: "著者")
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/001.jpg"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "｜星《ほし》")])
        page.status = .completed
        project.pages = [page]
        try store.save(project)
        #expect(try ProjectStore(url: url).load(BookProject.self) == project)
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("Thumbnails").path))
    }
}
