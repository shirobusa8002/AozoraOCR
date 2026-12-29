import Foundation

struct RuntimeRelease: Codable, Equatable, Sendable {
    struct Asset: Codable, Equatable, Sendable {
        let name: String
        let browser_download_url: URL
        let size: Int64
        let digest: String?
    }
    let tag_name: String
    let html_url: URL
    let published_at: Date
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    func validate() throws {
        guard !draft, !prerelease, !tag_name.isEmpty,
              html_url.scheme == "https", html_url.host == "github.com",
              html_url.path.hasPrefix("/ggml-org/llama.cpp/releases/") else { throw ReleaseCheckError.invalidResponse }
        for asset in assets {
            guard asset.size >= 0, asset.browser_download_url.scheme == "https",
                  asset.browser_download_url.host == "github.com",
                  asset.browser_download_url.path.hasPrefix("/ggml-org/llama.cpp/releases/download/") else { throw ReleaseCheckError.invalidResponse }
        }
    }
    enum Comparison: String, Sendable {
        case current = "正式最新版と一致", newer = "新しい正式版があります", ahead = "使用版は正式最新版より新しい版です", unknown = "バージョンの新旧を判定できません"
    }
    func comparison(to tag: String?) -> Comparison {
        guard let tag else { return .unknown }
        if tag == tag_name { return .current }
        func build(_ value: String) -> UInt64? {
            guard value.first == "b", value.count > 1, value.dropFirst().allSatisfy(\.isNumber) else { return nil }
            return UInt64(value.dropFirst())
        }
        guard let current = build(tag), let latest = build(tag_name), current != latest else { return .unknown }
        return latest > current ? .newer : .ahead
    }
}
struct ReleaseCheckCache: Codable, Equatable, Sendable {
    var release: RuntimeRelease?
    var etag: String?
    var checkedAt: Date?
    var attemptedAt: Date?
    var retryAfter: Date?
}
enum ReleaseCheckError: LocalizedError {
    case invalidResponse, http(Int), rateLimited(Date), offline(String)
    var errorDescription: String? {
        switch self {
        case .invalidResponse: "GitHubのリリース情報を解析できませんでした。"
        case .http(let status): "最新版を確認できませんでした（HTTP \(status)）。"
        case .rateLimited(let until): "GitHub APIの利用制限中です。\(until.formatted(date: .abbreviated, time: .standard))以降に再確認してください。"
        case .offline(let detail): "最新版を確認できませんでした。保存済みの情報を表示しています。\n\(detail)"
        }
    }
}

actor GitHubReleaseService {
    static let latestURL = URL(string: "https://api.github.com/repos/ggml-org/llama.cpp/releases/latest")!
    static let releasesURL = URL(string: "https://github.com/ggml-org/llama.cpp/releases")!
    private let cacheURL: URL
    private let transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private var checking = false

    init(cacheURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AozoraOCR/release-check.json"),
         transport: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) = { request in
             let (data, response) = try await URLSession.shared.data(for: request)
             guard let response = response as? HTTPURLResponse else { throw ReleaseCheckError.invalidResponse }
             return (data, response)
         }) {
        self.cacheURL = cacheURL; self.transport = transport
    }
    func cached() -> ReleaseCheckCache {
        guard let data = try? Data(contentsOf: cacheURL), let cache = try? JSONDecoder().decode(ReleaseCheckCache.self, from: data) else { return ReleaseCheckCache() }
        do { try cache.release?.validate(); return cache }
        catch { return ReleaseCheckCache() }
    }
    private func save(_ cache: ReleaseCheckCache) throws {
        try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic)
    }
    func check(now: Date = Date()) async throws -> ReleaseCheckCache {
        var cache = cached()
        if let retryAfter = cache.retryAfter, now < retryAfter { throw ReleaseCheckError.rateLimited(retryAfter) }
        guard !checking else { throw ReleaseCheckError.offline("確認処理が実行中です。") }
        checking = true; defer { checking = false }
        cache.attemptedAt = now
        var request = URLRequest(url: Self.latestURL)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("AozoraOCR", forHTTPHeaderField: "User-Agent")
        if cache.release != nil, let etag = cache.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (data, response) = try await transport(request)
            if response.statusCode == 429 || (response.statusCode == 403 &&
                (response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" || response.value(forHTTPHeaderField: "Retry-After") != nil)) {
                let delay = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init).map { now.addingTimeInterval(max(60, $0)) }
                let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
                cache.retryAfter = max(now.addingTimeInterval(60), delay ?? reset ?? now)
                throw ReleaseCheckError.rateLimited(cache.retryAfter!)
            }
            switch response.statusCode {
            case 304:
                guard cache.release != nil else { throw ReleaseCheckError.invalidResponse }
            case 200:
                guard data.count <= 2_097_152 else { throw ReleaseCheckError.invalidResponse }
                let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                let release: RuntimeRelease
                do { release = try decoder.decode(RuntimeRelease.self, from: data); try release.validate() }
                catch { throw ReleaseCheckError.invalidResponse }
                cache.release = release
                cache.etag = response.value(forHTTPHeaderField: "ETag")
            default: throw ReleaseCheckError.http(response.statusCode)
            }
            cache.checkedAt = now; cache.retryAfter = nil
            try save(cache)
            return cache
        } catch {
            try? save(cache)
            if let error = error as? ReleaseCheckError { throw error }
            if Task.isCancelled { throw CancellationError() }
            throw ReleaseCheckError.offline(error.localizedDescription)
        }
    }
}
