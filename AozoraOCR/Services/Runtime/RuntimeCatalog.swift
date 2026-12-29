import Foundation

struct RuntimeSelection: Codable, Equatable, Sendable {
    var currentID: String?
    var previousID: String?
}
struct RuntimeCatalogEntry: Identifiable, Sendable {
    let id: String
    let descriptor: RuntimeDescriptor?
    let problem: String?
}
struct RuntimeCatalog: Sendable {
    let directory: URL
    let bundledDirectory: URL
    let inspect: @Sendable (URL, RuntimeManifest) async throws -> Void
    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AozoraOCR/Runtimes"),
         bundledDirectory: URL = RuntimeDescriptor.bundledDirectory,
         inspect: @escaping @Sendable (URL, RuntimeManifest) async throws -> Void = { try await RuntimeCatalog.inspectPackage(directory: $0, manifest: $1) }) {
        self.directory = directory; self.bundledDirectory = bundledDirectory; self.inspect = inspect
    }
    var selectionURL: URL { directory.deletingLastPathComponent().appendingPathComponent("runtime-selection.json") }
    func selection() throws -> RuntimeSelection {
        guard FileManager.default.fileExists(atPath: selectionURL.path) else { return RuntimeSelection() }
        let selection = try JSONDecoder().decode(RuntimeSelection.self, from: Data(contentsOf: selectionURL))
        guard [selection.currentID, selection.previousID].compactMap({ $0 }).allSatisfy(RuntimeValidationStore.validID) else { throw LocalInferenceError.startup("使用版設定が不正です。同梱版への復旧を選択してください。") }
        return selection
    }
    func descriptor(id: String?) throws -> RuntimeDescriptor {
        guard let id, id != "__bundled__" else { return try RuntimeDescriptor.load(directory: bundledDirectory) }
        guard RuntimeValidationStore.validID(id) else { throw LocalInferenceError.startup("ランタイムIDが不正です。") }
        let descriptor = try RuntimeDescriptor.load(directory: directory.appendingPathComponent(id), origin: .installed)
        guard descriptor.manifest?.id == id else { throw LocalInferenceError.startup("ランタイムIDと格納先が一致しません。") }
        return descriptor
    }
    func current() throws -> RuntimeDescriptor { try descriptor(id: selection().currentID) }
    func entries() throws -> [RuntimeCatalogEntry] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).map { url in
            do { return RuntimeCatalogEntry(id: url.lastPathComponent, descriptor: try descriptor(id: url.lastPathComponent), problem: nil) }
            catch { return RuntimeCatalogEntry(id: url.lastPathComponent, descriptor: nil, problem: error.localizedDescription) }
        }
    }
    func register(source: URL) async throws -> RuntimeDescriptor {
        let manifest = try RuntimeManifest.load(from: source)
        try manifest.verifyFiles(in: source)
        try await inspect(source, manifest)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(manifest.id)
        if FileManager.default.fileExists(atPath: destination.path) {
            let existing = try RuntimeManifest.load(from: destination)
            guard existing == manifest else { throw LocalInferenceError.startup("同じIDの別ビルドが登録済みです。既存版は上書きしません。") }
            try existing.verifyFiles(in: destination)
            return try descriptor(id: manifest.id)
        }
        let staging = directory.appendingPathComponent(".pending-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for name in RuntimeManifest.requiredFiles + [RuntimeManifest.fileName] {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: staging.appendingPathComponent(name))
        }
        try manifest.verifyFiles(in: staging)
        try await inspect(staging, manifest)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: destination)
        return try descriptor(id: manifest.id)
    }
    func saveSelection(_ selection: RuntimeSelection) throws {
        guard [selection.currentID, selection.previousID].compactMap({ $0 }).allSatisfy(RuntimeValidationStore.validID) else { throw LocalInferenceError.startup("使用版IDが不正です。") }
        try FileManager.default.createDirectory(at: selectionURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(selection).write(to: selectionURL, options: .atomic)
    }
    static func inspectPackage(directory: URL, manifest: RuntimeManifest) async throws {
        try manifest.validate()
        let required = manifest.minimumMacOS.split(separator: ".").compactMap { Int($0) }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let compatible = (version.majorVersion, version.minorVersion, version.patchVersion) >= (required[0], required[1], required.count > 2 ? required[2] : 0)
        let currentArchitecture = RuntimeEnvironment.current.architecture
        guard manifest.architectures.contains(currentArchitecture),
              compatible else {
            throw LocalInferenceError.startup("このMacに対応するランタイムではありません。")
        }
        for name in ["llama-server", "inference-supervisor"] {
            let executable = directory.appendingPathComponent(name)
            guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw LocalInferenceError.startup("実行権限がありません: \(name)") }
            let binary = try RuntimeMachO.inspect(executable)
            guard binary.architectures == Set(manifest.architectures) else { throw LocalInferenceError.startup("アーキテクチャがマニフェストと一致しません: \(name)") }
            let signed = try await RuntimeProcessTools.run("/usr/bin/codesign", ["--verify", "--strict", executable.path])
            guard signed.status == 0 else { throw LocalInferenceError.startup("署名を検証できません: \(name)\n\(signed.output)") }
        }
    }
}
