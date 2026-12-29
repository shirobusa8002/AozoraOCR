import CryptoKit
import Foundation

struct RuntimeManifest: Codable, Equatable, Sendable {
    static let bundledTag = "b13743"
    static let bundledCommit = "7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9"
    static let fileName = "runtime-manifest.json"
    static let requiredFiles = ["llama-server", "inference-supervisor", "llama.cpp-LICENSE.txt", "llama.cpp-NOTICES.txt", "llama.cpp-revision.txt"]
    let schemaVersion: Int
    let id: String
    let tag: String
    let commit: String
    let sourceURL: URL
    let sourceSHA256: String
    let minimumMacOS: String
    let builtAt: String
    let buildOS: String
    let architectures: [String]
    let files: [String: String]
    var supportedOptions: [String]? = nil

    static func load(from directory: URL) throws -> Self {
        let url = directory.appendingPathComponent(fileName)
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 131_072 else {
            throw LocalInferenceError.startup("マニフェストのファイル形式・サイズが不正です。")
        }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try value.validate()
        return value
    }
    func validate() throws {
        func hex(_ value: String, count: Int) -> Bool { value.count == count && value.allSatisfy { $0.isASCII && $0.isHexDigit } }
        guard schemaVersion == 1, !id.isEmpty, id.count < 100, id != ".", id != "..", id != "__bundled__",
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
              (2...3).contains(minimumMacOS.split(separator: ".", omittingEmptySubsequences: false).count),
              minimumMacOS.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ Int($0).map { $0 >= 0 } == true }),
              !tag.isEmpty, hex(commit, count: 40), hex(sourceSHA256, count: 64),
              sourceURL.absoluteString == "https://github.com/ggml-org/llama.cpp/archive/\(commit).tar.gz",
              !architectures.isEmpty, Set(architectures).isSubset(of: ["arm64", "x86_64"]),
              Set(files.keys) == Set(Self.requiredFiles), files.values.allSatisfy({ hex($0, count: 64) }) else {
            throw LocalInferenceError.startup("ランタイムのマニフェストが不正です。")
        }
    }
    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { try Task.checkCancellation(); hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    func verifyFiles(in directory: URL) throws {
        try validate()
        for (name, expected) in files {
            let url = directory.appendingPathComponent(name)
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true,
                  try Self.sha256(url) == expected else { throw LocalInferenceError.startup("ランタイムのファイルが破損・変更されています: \(name)") }
        }
        let revision = try String(contentsOf: directory.appendingPathComponent("llama.cpp-revision.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard revision == commit else { throw LocalInferenceError.startup("マニフェストとリビジョン情報が一致しません。") }
    }
}

struct RuntimeDescriptor: Equatable, Sendable {
    enum Origin: String, Codable, Sendable { case bundled = "アプリ同梱", installed = "追加インストール" }
    let directory: URL
    let origin: Origin
    let manifest: RuntimeManifest?
    let commit: String
    var tag: String? { manifest?.tag ?? (commit == RuntimeManifest.bundledCommit ? RuntimeManifest.bundledTag : nil) }
    var displayVersion: String { tag ?? "タグ不明" }
    static var bundledDirectory: URL { Bundle.main.resourceURL!.appendingPathComponent("Inference") }
    static func load(directory: URL = bundledDirectory, origin: Origin = .bundled) throws -> Self {
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent(RuntimeManifest.fileName).path) {
            let manifest = try RuntimeManifest.load(from: directory)
            return Self(directory: directory, origin: origin, manifest: manifest, commit: manifest.commit)
        }
        let revision = try String(contentsOf: directory.appendingPathComponent("llama.cpp-revision.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard revision.count == 40, revision.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw LocalInferenceError.startup("リビジョン情報が不正です。") }
        return Self(directory: directory, origin: origin, manifest: nil, commit: revision)
    }
}
