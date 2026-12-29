import Foundation
import Testing
@testable import AozoraOCR

struct RuntimeCatalogTests {
    @Test func registrationCopiesKnownFilesAndNeverReplacesExistingVersion() async throws {
        let (source, manifest) = try makeRuntimeFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: root) }
        let catalog = RuntimeCatalog(directory: root.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in })
        let registered = try await catalog.register(source: source)
        #expect(registered.origin == .installed)
        #expect(try RuntimeManifest.load(from: registered.directory) == manifest)
        try catalog.saveSelection(RuntimeSelection(currentID: manifest.id, previousID: "__bundled__"))
        #expect(try catalog.current().directory == registered.directory)
        #expect(try catalog.selection().previousID == "__bundled__")
        try Data("changed".utf8).write(to: source.appendingPathComponent("llama-server"))
        await #expect(throws: (any Error).self) { try await catalog.register(source: source) }
        try manifest.verifyFiles(in: registered.directory)
        #expect(try catalog.current().directory == registered.directory)
    }
    @Test func rejectedPackagesAndCorruptSelectionDoNotSelectFallbackSilently() async throws {
        let (source, _) = try makeRuntimeFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: root) }
        let catalog = RuntimeCatalog(directory: root.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in throw LocalInferenceError.startup("signature rejected") })
        await #expect(throws: LocalInferenceError.self) { try await catalog.register(source: source) }
        #expect(try catalog.entries().isEmpty)
        try catalog.saveSelection(RuntimeSelection(currentID: "missing", previousID: "__bundled__"))
        #expect(throws: (any Error).self) { try catalog.current() }
        try Data("{}invalid".utf8).write(to: catalog.selectionURL)
        #expect(throws: (any Error).self) { try catalog.selection() }
        #expect(try catalog.descriptor(id: nil).origin == .bundled)
    }
    @Test func symlinkedRuntimeFilesAreRejectedBeforeInspection() async throws {
        let (source, _) = try makeRuntimeFixture()
        defer { try? FileManager.default.removeItem(at: source) }
        let server = source.appendingPathComponent("llama-server")
        let original = source.appendingPathComponent("original")
        try FileManager.default.moveItem(at: server, to: original)
        try FileManager.default.createSymbolicLink(at: server, withDestinationURL: original)
        let catalog = RuntimeCatalog(directory: source.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in Issue.record("Symlink must fail first") })
        await #expect(throws: LocalInferenceError.self) { try await catalog.register(source: source) }
    }
}

private actor InterruptedRegistration {
    var calls = 0
    func inspect() throws {
        calls += 1
        if calls == 2 { throw CancellationError() }
    }
}
extension RuntimeCatalogTests {
    @Test func interruptedRegistrationRemovesStagingAndKeepsSelection() async throws {
        let (source, _) = try makeRuntimeFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: root) }
        let interruption = InterruptedRegistration()
        let catalog = RuntimeCatalog(directory: root.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in try await interruption.inspect() })
        await #expect(throws: CancellationError.self) { try await catalog.register(source: source) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: catalog.directory.path).isEmpty)
        #expect(try catalog.selection().currentID == nil)
    }
}

private actor RegistrationBarrier {
    var calls = 0
    var reached = false
    var continuation: CheckedContinuation<Void, Never>?
    func inspect() async {
        calls += 1
        if calls == 2 {
            reached = true
            await withCheckedContinuation { continuation = $0 }
        }
    }
    func release() { continuation?.resume(); continuation = nil }
}
extension RuntimeCatalogTests {
    @Test func cancellationAfterInspectionCannotCommitRegisteredVersion() async throws {
        let (source, _) = try makeRuntimeFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: root) }
        let barrier = RegistrationBarrier()
        let catalog = RuntimeCatalog(directory: root.appendingPathComponent("Runtimes"), bundledDirectory: source, inspect: { _, _ in await barrier.inspect() })
        let registration = Task { try await catalog.register(source: source) }
        while await !barrier.reached { try await Task.sleep(for: .milliseconds(5)) }
        registration.cancel(); await barrier.release()
        do { _ = try await registration.value; Issue.record("Cancelled registration must not commit") }
        catch is CancellationError { }
        #expect(try FileManager.default.contentsOfDirectory(atPath: catalog.directory.path).isEmpty)
    }
}
