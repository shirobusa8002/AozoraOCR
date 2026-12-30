import Darwin
import Foundation

struct ComparisonRun {
    let loadMS: Double
    let replies: [Reply]
}

enum WorkerMode {
    case standard, profile, rows2, rows2XXS, pair

    func validate(_ reply: Reply) throws {
        guard self == .pair || reply.pairedDecodes == nil,
              self == .profile ? reply.metal?.isComplete == true : reply.metal == nil,
              self == .rows2 ? (reply.iq3Rows2Calls ?? 0) > 0 : reply.iq3Rows2Calls == nil,
              self == .rows2XXS ? (reply.iq3XXSRows2Calls ?? 0) > 0 : reply.iq3XXSRows2Calls == nil else {
            throw MetalSampleError.unexpectedOrIncomplete
        }
    }
}

struct Backends {
    let runtime, worker: URL
    let manifest: RuntimeManifest
    let configuration: LocalModelConfiguration
    let settings: OCRSettings

    func http(_ pages: [FrozenPage]) async throws -> ComparisonRun {
        let engine = LocalInferenceEngine(runtimeDirectory: runtime, persistDiagnostics: false)
        do {
            let start = ContinuousClock.now
            let connection = try await engine.ensureReady(configuration: configuration)
            let loadMS = elapsedMS(since: start)
            var local = settings
            local.endpoint = connection.endpoint
            let client = OCRClient(bearerToken: connection.token)
            var replies = [Reply]()
            for page in pages {
                let start = ContinuousClock.now
                let data = try await client.sendPreparedPayload(page.body, settings: local)
                replies.append(try Reply.http(data, elapsed: elapsedMS(since: start)))
            }
            await engine.stop()
            return ComparisonRun(loadMS: loadMS, replies: replies)
        } catch {
            await engine.stop()
            throw error
        }
    }

    func direct(_ pages: [FrozenPage], mode: WorkerMode = .standard) throws -> ComparisonRun {
        guard mode != .pair || pages.count == 2 else { throw OCRClientError.invalidResponse }
        struct Ready: Decodable { let revision: String }
        let urls = try configuration.resolve()
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = worker
        process.arguments = try LocalInferenceEngine.launchArguments(model: urls.model, projector: urls.projector,
                                                                     manifest: manifest, port: nil)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        switch mode {
        case .standard: break
        case .profile: process.environment?["AOZORA_PROFILE_METAL"] = "1"
        case .rows2: process.environment?["AOZORA_IQ3_ROWS2"] = "1"
        case .rows2XXS: process.environment?["AOZORA_IQ3_ROWS2"] = "xxs"
        case .pair: process.environment?["AOZORA_PAGE_PAIR"] = "1"
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let start = ContinuousClock.now
        try process.run()
        // Exactly one response per request. Bound both pipe I/O and process teardown.
        func withDeadline<T>(_ action: () throws -> T) rethrows -> T {
            let timeout = DispatchWorkItem {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + settings.timeout, execute: timeout)
            defer { timeout.cancel() }
            return try action()
        }
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning {
                process.terminate()
                withDeadline { process.waitUntilExit() }
            }
        }
        var pending = Data()
        func receive<T: Decodable>(_ type: T.Type) throws -> T {
            while true {
                if let end = pending.firstIndex(of: 10) {
                    let line = pending[..<end]
                    guard line.count <= 8 * 1024 * 1024 else { throw OCRClientError.invalidResponse }
                    pending.removeSubrange(...end)
                    return try JSONDecoder().decode(type, from: line)
                }
                let chunk = output.fileHandleForReading.availableData
                guard !chunk.isEmpty, pending.count <= 8 * 1024 * 1024 else {
                    throw OCRClientError.invalidResponse
                }
                pending.append(chunk)
            }
        }
        let ready = try withDeadline { try receive(Ready.self) }
        guard ready.revision == manifest.commit else { throw OCRClientError.invalidResponse }
        let loadMS = elapsedMS(since: start)
        var replies = [Reply]()
        let pairStart = ContinuousClock.now
        for (index, page) in pages.enumerated() {
            let start = mode == .pair ? pairStart : ContinuousClock.now
            var reply = try withDeadline {
                if mode != .pair || index == 0 {
                    for request in mode == .pair ? pages : [page] {
                        try input.fileHandleForWriting.write(contentsOf: request.body)
                        try input.fileHandleForWriting.write(contentsOf: Data([10]))
                    }
                }
                return try receive(Reply.self)
            }
            reply.roundTripMS = elapsedMS(since: start)
            try mode.validate(reply)
            replies.append(reply)
        }
        guard pending.isEmpty else { throw OCRClientError.invalidResponse }
        if mode == .pair {
            guard replies[0].pairedDecodes == nil, (replies[1].pairedDecodes ?? 0) > 0 else {
                throw MetalSampleError.unexpectedOrIncomplete
            }
        }
        try input.fileHandleForWriting.close()
        withDeadline { process.waitUntilExit() }
        guard process.terminationStatus == 0 else { throw OCRClientError.invalidResponse }
        return ComparisonRun(loadMS: loadMS, replies: replies)
    }
}

enum MetalSampleError: Error { case unexpectedOrIncomplete }
