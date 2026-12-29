import Foundation
import Testing
@testable import AozoraOCR

struct RuntimeMachOTests {
    @Test func bundledBinaryCanBeInspectedWithoutDeveloperTools() async throws {
        let directory = RuntimeDescriptor.bundledDirectory
        let manifest = try RuntimeManifest.load(from: directory)
        for name in ["llama-server", "inference-supervisor"] {
            let value = try RuntimeMachO.inspect(directory.appendingPathComponent(name))
            #expect(value.architectures == ["arm64", "x86_64"])
            #expect(!value.libraries.isEmpty)
        }
        try await RuntimeCatalog.inspectPackage(directory: directory, manifest: manifest)
    }
    @Test func truncatedAndMalformedExecutablesAreRejected() {
        for data in [Data(), Data([0xca, 0xfe, 0xba, 0xbe, 0xff, 0xff, 0xff, 0xff]), Data(repeating: 0xff, count: 128)] {
            #expect(throws: LocalInferenceError.self) { try RuntimeMachO.inspect(data: data) }
        }
    }
}
