import AppKit
import Darwin
import Foundation
import Testing
@testable import AozoraOCR

private func residentBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
    return result == KERN_SUCCESS ? info.resident_size : 0
}

@MainActor
struct QueueLoadTests {
    @Test func processes300SyntheticPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 900, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.bitmapData!.initialize(repeating: 210, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        let imageURL = root.appendingPathComponent("synthetic.jpg")
        try bitmap.representation(using: .jpeg, properties: [:])!.write(to: imageURL)
        let packageURL = root.appendingPathComponent("load.aozoraocr")
        var project = BookProject()
        project.pages = (0..<300).map { OCRPage(sourceURL: imageURL, order: $0) }
        try ProjectStore(url: packageURL, create: true).save(project)
        let model = ProjectViewModel(recognize: { page, settings in
            _ = try ImageProcessor().prepareImage(page: page, settings: settings)
            return OCRResponse(result: OCRResult(blocks: [TextBlock(type: .paragraph, text: "合成本文")]), rawResponse: "{}", needsReview: false)
        })
        model.open(packageURL)
        let start = residentBytes(); var peak = start
        model.start()
        var nextSample = 50
        while model.isRunning {
            let current = residentBytes(); peak = max(peak, current)
            if model.completedCount >= nextSample { print("300-page sample: page=\(model.completedCount), resident=\(current)"); nextSample += 50 }
            try await Task.sleep(for: .milliseconds(10))
        }
        let end = residentBytes()
        print("300-page resident bytes: start=\(start), peak=\(peak), end=\(end)")
        #expect(model.completedCount == 300)
        #expect(try ProjectStore(url: packageURL).load(BookProject.self).pages.filter { $0.status == .completed }.count == 300)
    }
}
