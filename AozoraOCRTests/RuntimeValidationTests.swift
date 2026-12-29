import Foundation
import Testing
@testable import AozoraOCR

struct RuntimeValidationTests {
    @Test func verificationIsBoundToExactFilesModelsSettingsAndEnvironment() throws {
        let (directory, manifest) = try makeRuntimeFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = directory.appendingPathComponent("model.gguf")
        let projector = directory.appendingPathComponent("mmproj.gguf")
        try Data("model".utf8).write(to: model); try Data("projector".utf8).write(to: projector)
        let context = try RuntimeValidationContext.make(manifest: manifest, model: model, projector: projector, settings: OCRSettings(), fixturesFingerprint: "fixture-v1")
        let store = RuntimeValidationStore(directory: directory.appendingPathComponent("records"))
        var record = RuntimeValidationRecord(runtimeID: manifest.id, context: context, status: .running, startedAt: Date())
        try store.save(record)
        #expect(store.status(for: manifest.id, context: context) == .unverified)
        record.status = .passed; record.completedAt = Date()
        record.checks = Dictionary(uniqueKeysWithValues: RuntimeValidationRecord.requiredChecks.map { ($0, true) })
        record.pages = Array(repeating: RuntimePageMetric(fixture: "fixture", seconds: 1, characterErrors: 0, referenceCharacters: 1, rubyMatched: 1, rubyExpected: 1, blockTypesMatch: true), count: 3)
        try store.save(record)
        #expect(store.status(for: manifest.id, context: context) == .passed)
        try Data("different model".utf8).write(to: model)
        let changed = try RuntimeValidationContext.make(manifest: manifest, model: model, projector: projector, settings: OCRSettings(), fixturesFingerprint: "fixture-v1")
        #expect(store.status(for: manifest.id, context: changed) == .unverified)
        #expect(store.status(for: "different-version", context: context) == .unverified)
        let foreign = RuntimeValidationContext(runtimeFingerprint: context.runtimeFingerprint, modelSHA256: context.modelSHA256,
            projectorSHA256: context.projectorSHA256, settingsFingerprint: context.settingsFingerprint, fixturesFingerprint: context.fixturesFingerprint,
            environment: RuntimeEnvironment(osVersion: "different OS", architecture: "x86_64", chip: "Intel", memoryBytes: 1, applicationVersion: "other"), procedureVersion: "1")
        #expect(store.status(for: manifest.id, context: foreign) == .unverified)
        record.status = .failed; try store.save(record)
        #expect(store.status(for: manifest.id, context: context) == .failed)
    }
    @Test func recordPathsCannotEscapeValidationDirectory() {
        #expect(!RuntimeValidationStore.validID("../other"))
        #expect(!RuntimeValidationStore.validID(".."))
        #expect(!RuntimeValidationStore.validID("/tmp/report"))
        #expect(RuntimeValidationStore.validID("b13743-7635c1fd4ea1"))
    }
}
