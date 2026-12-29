import Foundation
import Testing
@testable import AozoraOCR

private let releaseJSON = """
{"tag_name":"b13750","html_url":"https://github.com/ggml-org/llama.cpp/releases/tag/b13750","published_at":"2026-12-30T00:00:00Z","body":"Changes <script>example</script>","draft":false,"prerelease":false,"assets":[{"name":"macos.zip","browser_download_url":"https://github.com/ggml-org/llama.cpp/releases/download/b13750/macos.zip","size":42,"digest":"sha256:abc"}]}
"""
private actor ReleaseReplies {
    var count = 0
    func reply(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        count += 1
        #expect(request.httpMethod == "GET")
        #expect(request.url == GitHubReleaseService.latestURL)
        if count == 1 {
            return (Data(releaseJSON.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "release-tag"])!)
        }
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "release-tag")
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 304, httpVersion: nil, headerFields: nil)!)
    }
}
struct GitHubReleaseTests {
    @Test func releaseComparisonDoesNotUseLexicalOrder() throws {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let release = try decoder.decode(RuntimeRelease.self, from: Data(releaseJSON.utf8))
        try release.validate()
        #expect(release.comparison(to: "b999") == .newer)
        #expect(release.comparison(to: "b13750") == .current)
        #expect(release.comparison(to: "b20000") == .ahead)
        #expect(release.comparison(to: "custom") == .unknown)
        #expect(release.comparison(to: nil) == .unknown)
    }
    @Test func successfulCheckAndConditionalCache() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let replies = ReleaseReplies()
        let service = GitHubReleaseService(cacheURL: url, transport: { try await replies.reply($0) })
        let first = try await service.check(now: Date(timeIntervalSince1970: 1000))
        let next = try await service.check(now: Date(timeIntervalSince1970: 2000))
        #expect(next.release == first.release)
        #expect(next.checkedAt == Date(timeIntervalSince1970: 2000))
        #expect(await service.cached() == next)
    }
    @Test func failurePreservesLastSuccessAndRateLimitSuppressesRequests() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let seed = GitHubReleaseService(cacheURL: url, transport: { request in
            (Data(releaseJSON.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let baseline = try await seed.check(now: Date(timeIntervalSince1970: 100))
        let limited = GitHubReleaseService(cacheURL: url, transport: { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "120"])!)
        })
        await #expect(throws: ReleaseCheckError.self) { try await limited.check(now: Date(timeIntervalSince1970: 200)) }
        await #expect(throws: ReleaseCheckError.self) { try await limited.check(now: Date(timeIntervalSince1970: 210)) }
        #expect(await limited.cached().attemptedAt == Date(timeIntervalSince1970: 200))
        #expect(await limited.cached().release == baseline.release)
        #expect(await limited.cached().checkedAt == baseline.checkedAt)
        let offline = GitHubReleaseService(cacheURL: url, transport: { _ in throw URLError(.timedOut) })
        await #expect(throws: ReleaseCheckError.self) { try await offline.check(now: Date(timeIntervalSince1970: 400)) }
        #expect(await offline.cached().checkedAt == baseline.checkedAt)
    }
    @Test func malformedPrereleaseAndHTTPFailuresNeverBecomeLatest() async throws {
        for (body, status) in [("not JSON", 200), (releaseJSON.replacingOccurrences(of: "\"prerelease\":false", with: "\"prerelease\":true"), 200), (releaseJSON.replacingOccurrences(of: "\"draft\":false", with: "\"draft\":true"), 200), ("", 500), ("", 304)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let service = GitHubReleaseService(cacheURL: url, transport: { request in
                (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            })
            await #expect(throws: ReleaseCheckError.self) { try await service.check() }
            #expect(await service.cached().release == nil)
            #expect(await service.cached().checkedAt == nil)
        }
    }
}

@MainActor
struct RuntimeUpdateViewModelTests {
    @Test func failedRefreshCannotClaimCacheIsCurrent() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let initial = GitHubReleaseService(cacheURL: url, transport: { request in
            (Data(releaseJSON.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        _ = try await initial.check()
        let model = RuntimeUpdateViewModel(service: GitHubReleaseService(cacheURL: url, transport: { _ in throw URLError(.notConnectedToInternet) }))
        await model.restoreCache()
        #expect(model.cache.release != nil)
        #expect(!model.confirmedThisSession)
        await model.check()
        #expect(model.cache.release != nil)
        #expect(!model.confirmedThisSession)
        #expect(model.checkError != nil)
        #expect(!model.isChecking)
    }
}
