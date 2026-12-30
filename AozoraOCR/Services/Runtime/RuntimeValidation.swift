import CryptoKit
import Darwin
import Foundation

struct RuntimeEnvironment: Codable, Equatable, Sendable {
    let osVersion: String
    let architecture: String
    let chip: String
    let memoryBytes: UInt64
    let applicationVersion: String
    static var current: Self {
        var length = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &length, nil, 0)
        var bytes = [CChar](repeating: 0, count: max(1, length))
        sysctlbyname("machdep.cpu.brand_string", &bytes, &length, nil, 0)
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return Self(osVersion: ProcessInfo.processInfo.operatingSystemVersionString, architecture: architecture,
                    chip: String(cString: bytes), memoryBytes: ProcessInfo.processInfo.physicalMemory,
                    applicationVersion: "\(version) (\(build))")
    }
}
struct RuntimeValidationContext: Codable, Equatable, Sendable {
    static let procedureVersion = "3"
    let runtimeFingerprint: String
    let modelSHA256: String
    let projectorSHA256: String
    let settingsFingerprint: String
    let fixturesFingerprint: String
    let environment: RuntimeEnvironment
    let procedureVersion: String
    static func fingerprint<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
    }
    static func make(manifest: RuntimeManifest, model: URL, projector: URL, settings: OCRSettings, fixturesFingerprint: String) throws -> Self {
        // Transport addresses and user-facing external model IDs do not change embedded inference.
        var normalized = settings; normalized.backend = .embedded; normalized.endpoint = ""; normalized.model = InferenceConnection.modelAlias; normalized.promptVersion = OCRSettings().promptVersion
        return try Self(runtimeFingerprint: fingerprint(manifest), modelSHA256: RuntimeManifest.sha256(model),
                        projectorSHA256: RuntimeManifest.sha256(projector), settingsFingerprint: fingerprint(normalized),
                        fixturesFingerprint: fixturesFingerprint, environment: .current, procedureVersion: procedureVersion)
    }
}
enum RuntimeValidationStatus: String, Codable, Sendable {
    case unverified = "未検証", running = "検証中", passed = "合格", failed = "不合格"
}
struct RuntimePageMetric: Codable, Equatable, Sendable {
    let fixture: String
    let seconds: Double
    let characterErrors: Int
    let referenceCharacters: Int
    let rubyMatched: Int
    let rubyExpected: Int
    let blockTypesMatch: Bool
    var pageNumberMatches: Bool = true
}
struct RuntimeValidationRecord: Codable, Equatable, Sendable {
    static let requiredChecks = ["load", "ocr-and-accuracy", "save-reload-export", "cancel", "timeout", "unexpected-exit", "release-reload"]
    let runtimeID: String
    let context: RuntimeValidationContext
    var status: RuntimeValidationStatus
    var startedAt: Date
    var completedAt: Date?
    var checks: [String: Bool] = [:]
    var pages: [RuntimePageMetric] = []
    var failures: [String] = []
    var loadSeconds: Double?
    var memorySamples: [UInt64] = []
    var baselineRuntimeID: String?
    var baselinePages: [RuntimePageMetric] = []
    var reportDirectory: String?
}
struct RuntimeValidationStore: Sendable {
    let directory: URL
    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AozoraOCR/RuntimeValidation")) { self.directory = directory }
    func save(_ record: RuntimeValidationRecord) throws {
        guard Self.validID(record.runtimeID) else { throw LocalInferenceError.startup("検証記録のランタイムIDが不正です。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: directory.appendingPathComponent(record.runtimeID + ".json"), options: .atomic)
    }
    func record(for id: String) -> RuntimeValidationRecord? {
        guard Self.validID(id), let data = try? Data(contentsOf: directory.appendingPathComponent(id + ".json")) else { return nil }
        return try? JSONDecoder().decode(RuntimeValidationRecord.self, from: data)
    }
    func status(for id: String, context: RuntimeValidationContext) -> RuntimeValidationStatus {
        guard let record = record(for: id), record.runtimeID == id, record.context == context else { return .unverified }
        // A process interrupted during validation must never appear to still be testing after restart.
        if record.status == .passed {
            guard record.completedAt != nil, record.failures.isEmpty, record.pages.count >= 3,
                  RuntimeValidationRecord.requiredChecks.allSatisfy({ record.checks[$0] == true }) else { return .unverified }
        }
        return record.status == .running ? .unverified : record.status
    }
    static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.count < 100 && value != "." && value != ".." && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }
}
