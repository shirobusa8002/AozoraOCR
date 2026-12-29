import Combine
import Foundation

@MainActor
final class RuntimeUpdateViewModel: ObservableObject {
    @Published private(set) var cache = ReleaseCheckCache()
    @Published private(set) var isChecking = false
    @Published private(set) var checkError: String?
    @Published private(set) var confirmedThisSession = false
    @Published private(set) var currentRuntime = try? RuntimeDescriptor.load()
    private let service: GitHubReleaseService
    init(service: GitHubReleaseService = GitHubReleaseService()) { self.service = service }
    func restoreCache() async { if !isChecking { cache = await service.cached() } }
    func check() async {
        guard !isChecking else { return }
        isChecking = true; checkError = nil; confirmedThisSession = false
        defer { isChecking = false }
        do { cache = try await service.check(); confirmedThisSession = true }
        catch { cache = await service.cached(); checkError = error.localizedDescription }
    }
}
