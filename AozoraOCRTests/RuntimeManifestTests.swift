import Foundation
import Testing
@testable import AozoraOCR

func makeRuntimeFixture() throws -> (URL, RuntimeManifest) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var files: [String: String] = [:]
    for name in RuntimeManifest.requiredFiles {
        let url = directory.appendingPathComponent(name)
        try Data((name == "llama.cpp-revision.txt" ? RuntimeManifest.bundledCommit + "\n" : name).utf8).write(to: url)
        files[name] = try RuntimeManifest.sha256(url)
    }
    let manifest = RuntimeManifest(schemaVersion: 1, id: "b13743-test", tag: "b13743", commit: RuntimeManifest.bundledCommit,
        sourceURL: URL(string: "https://github.com/ggml-org/llama.cpp/archive/\(RuntimeManifest.bundledCommit).tar.gz")!,
        sourceSHA256: String(repeating: "a", count: 64), minimumMacOS: "15.0", builtAt: "2026-12-30T00:00:00Z", buildOS: "27.3",
        architectures: ["arm64", "x86_64"], files: files)
    try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent(RuntimeManifest.fileName))
    return (directory, manifest)
}
struct RuntimeManifestTests {
    @Test func manifestChecksExactFilesAndDetectsTampering() throws {
        let (directory, manifest) = try makeRuntimeFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try RuntimeManifest.load(from: directory) == manifest)
        try manifest.verifyFiles(in: directory)
        let descriptor = try RuntimeDescriptor.load(directory: directory, origin: .installed)
        #expect(descriptor.tag == "b13743")
        #expect(descriptor.origin == .installed)
        try Data("changed".utf8).write(to: directory.appendingPathComponent("llama-server"))
        #expect(throws: LocalInferenceError.self) { try manifest.verifyFiles(in: directory) }
    }
    @Test func legacyRevisionStillDisplaysWithoutGuessingCustomTags() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let revision = directory.appendingPathComponent("llama.cpp-revision.txt")
        try (RuntimeManifest.bundledCommit + "\n").write(to: revision, atomically: true, encoding: .utf8)
        #expect(try RuntimeDescriptor.load(directory: directory).tag == "b13743")
        try String(repeating: "a", count: 40).write(to: revision, atomically: true, encoding: .utf8)
        #expect(try RuntimeDescriptor.load(directory: directory).tag == nil)
    }
    @Test func corruptManifestIsNotSilentlyTreatedAsLegacy() throws {
        let (directory, _) = try makeRuntimeFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try RuntimeManifest.bundledCommit.write(to: directory.appendingPathComponent("llama.cpp-revision.txt"), atomically: true, encoding: .utf8)
        try Data("{}".utf8).write(to: directory.appendingPathComponent(RuntimeManifest.fileName))
        #expect(throws: (any Error).self) { try RuntimeDescriptor.load(directory: directory) }
    }
}
