import Darwin
import Foundation

struct ComparisonRun {
    let loadMS: Double
    let replies: [Reply]
    var placement: CPUPlacement?
    var deliveredMS: [Double] = []
}

enum WorkerMode {
    case standard, profile, rows2, rows2XXS, pair, pairs, firstThenPairs, profilePair, fixedPair, packControl, packed, packAudit

    var singlePair: Bool { self == .pair || self == .profilePair || self == .fixedPair }
    var packTrial: Bool { self == .packControl || self == .packed || self == .packAudit }
    var grouped: Bool { packTrial || self == .pairs || self == .firstThenPairs }

    func groups(_ count: Int) -> [Range<Int>] {
        var result = [Range<Int>]()
        var i = 0
        while i < count {
            let two = packTrial || singlePair || self == .pairs || (self == .firstThenPairs && i > 0)
            let end = min(i + (two ? 2 : 1), count)
            result.append(i..<end)
            i = end
        }
        return result
    }

    func validate(_ reply: Reply) throws {
        guard self == .profilePair || reply.pairProfile == nil,
              self == .fixedPair || reply.fixedCalls == nil,
              singlePair || grouped || reply.pairedDecodes == nil,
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

    func direct(_ pages: [FrozenPage], mode: WorkerMode = .standard, cpu: CPUVariant? = nil,
                preparation: PreparationTrial? = nil,
                onDelivery: (Int, Reply) throws -> Void = { _, _ in }) throws -> ComparisonRun {
        guard !mode.singlePair || pages.count == 2 else { throw OCRClientError.invalidResponse }
        struct Ready: Decodable { let revision: String; let groupProtocol: Int?; let packReady: Bool?; let placement: CPUPlacement? }
        let urls = try configuration.resolve()
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = worker
        process.arguments = try LocalInferenceEngine.launchArguments(model: urls.model, projector: urls.projector,
                                                                     manifest: manifest, port: nil)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        if let cpu {
            guard mode == .standard else { throw OCRClientError.invalidResponse }
            process.arguments = try cpu.arguments(process.arguments ?? [])
            process.environment?["AOZORA_CPU_TRIAL"] = "1"
        }
        if preparation != nil {
            guard mode == .standard, cpu == nil, pages.isEmpty else { throw OCRClientError.invalidResponse }
            process.environment?["AOZORA_PREPARE_TRIAL"] = "1"
        }
        switch mode {
        case .standard: break
        case .profile: process.environment?["AOZORA_PROFILE_METAL"] = "1"
        case .rows2: process.environment?["AOZORA_IQ3_ROWS2"] = "1"
        case .rows2XXS: process.environment?["AOZORA_IQ3_ROWS2"] = "xxs"
        case .fixedPair: process.environment?["AOZORA_PAGE_PAIR"] = "fixed"
        case .pair: process.environment?["AOZORA_PAGE_PAIR"] = "1"
        case .profilePair: process.environment?["AOZORA_PAGE_PAIR"] = "profile"
        case .packControl, .packed, .packAudit:
            process.environment?["AOZORA_PAGE_PAIR"] = "groups"
            process.environment?["AOZORA_PACK_TRIAL"] = "1"
            if mode != .packControl { process.environment?["AOZORA_PACK"] = "1" }
            if mode == .packAudit { process.environment?["AOZORA_PACK_AUDIT"] = "1" }
        case .pairs, .firstThenPairs: process.environment?["AOZORA_PAGE_PAIR"] = "groups"
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let start = ContinuousClock.now
        try process.run()
        // Exactly one response per request. Bound both pipe I/O and process teardown.
        func withDeadline<T>(_ action: () throws -> T) rethrows -> T {
            let timeout = DispatchWorkItem {
                if process.isRunning {
                    if cpu != nil { FileHandle.standardError.write(Data("CPU trial worker deadline exceeded\n".utf8)) }
                    kill(process.processIdentifier, SIGKILL)
                }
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
        guard ready.packReady == (mode.packTrial ? mode != .packControl : nil) else { throw MetalSampleError.unexpectedOrIncomplete }
        guard ready.revision == manifest.commit, ready.groupProtocol == (mode.grouped ? 1 : nil)
        else { throw OCRClientError.invalidResponse }
        if let cpu {
            guard ready.placement?.matches(cpu) == true else { throw OCRClientError.invalidResponse }
        }
        let loadMS = elapsedMS(since: start)
        var replies = [Reply]()
        var deliveries = [Double]()
        let runStart = ContinuousClock.now
        for group in mode.groups(preparation?.pages.count ?? pages.count) {
            let body = try preparation?.body(group.lowerBound)
            let start = ContinuousClock.now
            try withDeadline {
                if mode.grouped {
                    try input.fileHandleForWriting.write(contentsOf: Data("\(group.count)\n".utf8))
                }
                for index in group {
                    try input.fileHandleForWriting.write(contentsOf: body ?? pages[index].body)
                    try input.fileHandleForWriting.write(contentsOf: Data([10]))
                }
            }
            preparation?.sent(group.lowerBound)
            for index in group {
                var reply = try withDeadline { try receive(Reply.self) }
                reply.roundTripMS = elapsedMS(since: start)
                deliveries.append(elapsedMS(since: runStart))
                try preparation?.received(reply)
                if cpu != nil && (reply.cpuMS ?? 0) <= 0 { throw OCRClientError.invalidResponse }
                try mode.validate(reply)
                guard reply.pageIndex == (mode.grouped ? index : nil) else { throw OCRClientError.invalidResponse }
                if group.count == 2 && index == group.last {
                    guard (reply.pairedDecodes ?? 0) > 0 else { throw MetalSampleError.unexpectedOrIncomplete }
                    if mode == .profilePair && reply.pairProfile?.valid(pairedDecodes: reply.pairedDecodes ?? 0) != true {
                        throw MetalSampleError.unexpectedOrIncomplete
                    }
                    if mode == .fixedPair && (reply.fixedCalls ?? 0) <= 0 {
                        throw MetalSampleError.unexpectedOrIncomplete
                    }
                } else if reply.fixedCalls != nil || reply.pairedDecodes != nil || reply.pairProfile != nil { throw MetalSampleError.unexpectedOrIncomplete }
                try onDelivery(index, reply)
                replies.append(reply)
            }
        }
        guard pending.isEmpty else { throw OCRClientError.invalidResponse }
        try input.fileHandleForWriting.close()
        withDeadline { process.waitUntilExit() }
        guard process.terminationStatus == 0 else { throw OCRClientError.invalidResponse }
        return ComparisonRun(loadMS: loadMS, replies: replies, placement: ready.placement, deliveredMS: deliveries)
    }
}

enum MetalSampleError: Error { case unexpectedOrIncomplete }
