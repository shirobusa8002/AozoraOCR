import Foundation

/// Inspect executables without requiring Xcode command line tools on the user's Mac.
enum RuntimeMachO {
    struct Inspection: Sendable { let architectures: Set<String>; let libraries: [String] }
    static func inspect(_ url: URL) throws -> Inspection { try inspect(data: Data(contentsOf: url, options: .mappedIfSafe)) }
    static func inspect(data: Data) throws -> Inspection {
        func invalid() -> LocalInferenceError { .startup("Mach-O実行形式またはロードコマンドが不正です。") }
        func u32(_ offset: Int, little: Bool = false) throws -> UInt32 {
            guard offset >= 0, offset <= data.count - 4 else { throw invalid() }
            return (0..<4).reduce(UInt32(0)) { value, index in
                value | (UInt32(data[offset + index]) << ((little ? index : 3 - index) * 8))
            }
        }
        func u64(_ offset: Int) throws -> Int {
            let value = (UInt64(try u32(offset)) << 32) | UInt64(try u32(offset + 4))
            guard value <= UInt64(Int.max) else { throw invalid() }; return Int(value)
        }
        func architecture(_ cpu: UInt32) throws -> String {
            switch cpu { case 0x0100000c: "arm64"; case 0x01000007: "x86_64"; default: throw invalid() }
        }
        let magic = try u32(0)
        var slices: [(start: Int, size: Int, cpu: UInt32?)] = []
        if magic == 0xcafebabe || magic == 0xcafebabf {
            let count = Int(try u32(4)); let stride = magic == 0xcafebabf ? 32 : 20
            guard (1...16).contains(count) else { throw invalid() }
            for index in 0..<count {
                let entry = 8 + index * stride
                let start = try stride == 32 ? u64(entry + 8) : Int(u32(entry + 8))
                let size = try stride == 32 ? u64(entry + 16) : Int(u32(entry + 12))
                guard start >= 8 + count * stride, start <= data.count, size >= 32, size <= data.count - start else { throw invalid() }
                slices.append((start, size, try u32(entry)))
            }
        } else { slices = [(0, data.count, nil)] }
        var architectures = Set<String>(); var libraries: [String] = []
        for slice in slices {
            let start = slice.start
            guard slice.size >= 32, try u32(start, little: true) == 0xfeedfacf,
                  try u32(start + 12, little: true) == 2 else { throw invalid() }
            let cpu = try u32(start + 4, little: true)
            guard slice.cpu == nil || slice.cpu == cpu else { throw invalid() }
            let arch = try architecture(cpu)
            guard architectures.insert(arch).inserted else { throw invalid() }
            let count = Int(try u32(start + 16, little: true))
            let commandBytes = Int(try u32(start + 20, little: true))
            guard count > 0, count <= 4096, commandBytes <= slice.size - 32 else { throw invalid() }
            let end = start + 32 + commandBytes
            var position = start + 32
            for _ in 0..<count {
                guard position <= end - 8 else { throw invalid() }
                let command = try u32(position, little: true)
                let size = Int(try u32(position + 4, little: true))
                guard size >= 8, size <= end - position else { throw invalid() }
                if [0x0c, 0x80000018, 0x8000001f, 0x20, 0x80000023].contains(command) {
                    guard size >= 24 else { throw invalid() }
                    let nameOffset = Int(try u32(position + 8, little: true))
                    guard nameOffset >= 24, nameOffset < size else { throw invalid() }
                    let bytes = data[(position + nameOffset)..<(position + size)]
                    guard let zero = bytes.firstIndex(of: 0), let path = String(data: bytes[..<zero], encoding: .utf8), path.hasPrefix("/") else { throw invalid() }
                    let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
                    guard normalized.hasPrefix("/usr/lib/") || normalized.hasPrefix("/System/Library/") else {
                        throw LocalInferenceError.startup("外部ライブラリに依存しています: \(path)")
                    }
                    libraries.append(path)
                }
                position += size
            }
            guard position == end else { throw invalid() }
        }
        return Inspection(architectures: architectures, libraries: libraries)
    }
}
