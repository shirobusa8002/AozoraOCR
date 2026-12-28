import Foundation
import Testing
@testable import AozoraOCR

private actor QueueStub {
    var calls = 0
    var disconnect = true
    func recognize(_ page: OCRPage, _ settings: OCRSettings) throws -> OCRResponse {
        calls += 1
        if disconnect { disconnect = false; throw LMStudioError.disconnected("test") }
        return OCRResponse(result: OCRResult(blocks: [TextBlock(type: .paragraph, text: "本文")]), rawResponse: "{}", needsReview: false)
    }
}

@MainActor
struct QueueTests {
    @Test func resumesAfterDisconnectAndProtectsProofreadPages() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aozoraocr")
        defer { try? FileManager.default.removeItem(at: url) }
        var project = BookProject()
        project.pages = (0..<300).map { OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/\($0).jpg"), order: $0) }
        project.pages[2].isProofread = true
        let store = try ProjectStore(url: url, create: true); try store.save(project)
        let stub = QueueStub()
        let model = ProjectViewModel { page, settings in try await stub.recognize(page, settings) }
        model.open(url); model.start()
        while model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.project.pages[0].status == .pending)
        model.start()
        while model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.completedCount == 299)
        #expect(model.project.pages[2].status == .pending)
        #expect(try ProjectStore(url: url).load(BookProject.self).pages[299].status == .completed)
    }
}
