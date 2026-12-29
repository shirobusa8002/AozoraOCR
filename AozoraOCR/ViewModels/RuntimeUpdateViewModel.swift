import Combine
import Foundation

@MainActor
final class RuntimeUpdateViewModel: ObservableObject {
    @Published private(set) var cache = ReleaseCheckCache()
    @Published private(set) var isChecking = false
    @Published private(set) var checkError: String?
    @Published private(set) var confirmedThisSession = false
    @Published private(set) var currentRuntime = try? RuntimeDescriptor.load()
    @Published private(set) var validationStatus = RuntimeValidationStatus.unverified
    @Published private(set) var isInspectingValidation = false
    @Published private(set) var validationDetails: String?
    func inspectValidation(config: LocalModelConfiguration, settings: OCRSettings) async {
        guard !isInspectingValidation else { return }
        isInspectingValidation = true
        defer { isInspectingValidation = false }
        do {
            guard let runtime = currentRuntime, let manifest = runtime.manifest else { throw LocalInferenceError.startup("検証状態の照合にはマニフェストが必要です。") }
            let context = try await Task.detached {
                let urls = try config.resolve()
                try manifest.verifyFiles(in: runtime.directory)
                return try RuntimeValidationContext.make(manifest: manifest, model: urls.model, projector: urls.projector, settings: settings, fixturesFingerprint: RuntimeRegressionCorpus.load().fingerprint)
            }.value
            validationStatus = RuntimeValidationStore().status(for: manifest.id, context: context)
            validationDetails = "\(context.environment.chip) / \(context.environment.architecture) / \(context.environment.osVersion)"
        } catch { validationStatus = .unverified; validationDetails = error.localizedDescription }
    }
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
