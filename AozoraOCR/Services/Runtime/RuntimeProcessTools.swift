import Darwin
import Foundation

enum RuntimeProcessTools {
    struct Result: Sendable { let status: Int32; let output: String }
    static func run(_ executable: String, _ arguments: [String], timeout: Duration = .seconds(15)) async throws -> Result {
        try await Task.detached {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close(); try? FileManager.default.removeItem(at: url) }
            let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
            process.standardOutput = output; process.standardError = output
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path]
            try process.run()
            let clock = ContinuousClock(); let deadline = clock.now.advanced(by: timeout)
            while process.isRunning, clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                while process.isRunning { try await Task.sleep(for: .milliseconds(25)) }
                throw LocalInferenceError.startup("検査コマンドがタイムアウトしました: \(executable)")
            }
            let data = try Data(contentsOf: url)
            return Result(status: process.terminationStatus, output: String(decoding: data.prefix(1_048_576), as: UTF8.self))
        }.value
    }
    static func memoryBytes(supervisorPID: Int32?) async -> UInt64 {
        guard let result = try? await run("/bin/ps", ["-axo", "pid=,ppid=,rss="]), result.status == 0 else { return 0 }
        return result.output.split(separator: "\n").reduce(UInt64(0)) { total, line in
            let values = line.split(whereSeparator: \.isWhitespace).compactMap { UInt64($0) }
            guard values.count == 3 else { return total }
            let own = values[0] == UInt64(getpid())
            let worker = supervisorPID.map { values[0] == UInt64($0) || values[1] == UInt64($0) } ?? false
            return total + ((own || worker) ? values[2] * 1024 : 0)
        }
    }
}
