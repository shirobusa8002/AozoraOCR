import Foundation

struct LocalModelConfiguration: Codable, Equatable, Sendable {
    var modelPath: String = ""
    var projectorPath: String = ""
    var modelBookmark: Data?
    var projectorBookmark: Data?
    static let defaultsKey = "localInferenceModels.v1"
    static let modelName = "Muse-Glimmer-1.5-30B-UD-IQ2_M.gguf"
    static let projectorName = "mmproj-Muse-Glimmer-1.5-30B-BF16.gguf"

    static func load(defaults: UserDefaults = .standard) -> Self {
        if let data = defaults.data(forKey: defaultsKey), let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".lmstudio/models/huihui-ai/Huihui-Muse-Glimmer-1.5-30B-abliterated-GGUF")
        var config = Self()
        for (isProjector, name) in [(false, modelName), (true, projectorName)] {
            let url = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { config.select(url, projector: isProjector) }
        }
        return config
    }
    func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self), defaults.data(forKey: Self.defaultsKey) != data { defaults.set(data, forKey: Self.defaultsKey) }
    }
    mutating func select(_ url: URL, projector: Bool) {
        let bookmark = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        if projector { projectorPath = url.path; projectorBookmark = bookmark }
        else { modelPath = url.path; modelBookmark = bookmark }
    }
    func resolve() throws -> (model: URL, projector: URL) {
        func url(_ path: String, _ bookmark: Data?) throws -> URL {
            guard !path.isEmpty else { throw LocalInferenceError.models("モデル本体と画像認識用プロジェクターを指定してください。") }
            if let bookmark {
                var stale = false
                if let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) { return resolved }
            }
            return URL(fileURLWithPath: path)
        }
        return try (url(modelPath, modelBookmark), url(projectorPath, projectorBookmark))
    }
    static func validateGGUF(_ url: URL) throws {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, (values.fileSize ?? 0) > 24 else { throw LocalInferenceError.models("GGUFファイルが空か、不正です: \(url.lastPathComponent)") }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard try file.read(upToCount: 4) == Data("GGUF".utf8) else { throw LocalInferenceError.models("GGUF形式ではありません: \(url.lastPathComponent)") }
        } catch let error as LocalInferenceError { throw error }
        catch { throw LocalInferenceError.models("モデルを開けません。設定で再指定してください: \(url.path)\n\(error.localizedDescription)") }
    }
}
