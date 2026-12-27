import Foundation
import Testing
import FujiKit

/// Shape-only header fixture for the physical *policy* path. Only used with in-memory test transports.
func testRAFSections(model: String = "X100VI", size: Int = 4096) -> Data {
    var bytes = FakeRawConvCamera.tinyRAF(model: model, size: size)
    for (i, field) in [108, 8, 116, 4, 120, size - 120].enumerated() {
        var word = UInt32(field).bigEndian
        withUnsafeBytes(of: &word) { bytes.replaceSubrange(84 + 4 * i ..< 88 + 4 * i, with: $0) }
    }
    bytes[108] = 0xff
    bytes[109] = 0xd8
    bytes[114] = 0xff
    bytes[115] = 0xd9
    return bytes
}

// This describes a third-party USB adapter as far as the converter is concerned.
// No internal protocol conformance or access to a real camera.
private final class ExternalRawTransport: PTPTransport {
    let fake = FakeRawConvCamera()
    func open(timeout: Duration) async throws { try await fake.open(timeout: timeout) }
    func close() async { await fake.close() }
    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        try await fake.transact(operation, params: params, dataOut: dataOut, timeout: timeout)
    }
}

@Suite("RAW input policy")
struct RawTransportTests {
    @Test("Ordinary third-party transports reject synthetic and malformed files before either upload command")
    func externalAdapter() async throws {
        let transport = ExternalRawTransport()
        let converter = FujiRawConverter(transport: transport)
        _ = try await converter.connect()
        let sections = testRAFSections()
        var missing = sections, overlap = sections, excessive = sections, badPreview = sections
        missing[91] = 0
        overlap[95] = 114
        excessive[104] = 255
        badPreview[108] = 0
        for data in [FakeRawConvCamera.tinyRAF(), missing, overlap, excessive, badPreview, sections.dropLast()] {
            await #expect(throws: RawConvError.self) { try await converter.loadRaf(data: data) }
        }
        #expect(await !transport.fake.ops.contains(FujiRawConverter.Op.sendObjectInfo))
        #expect(await !transport.fake.ops.contains(FujiRawConverter.Op.sendObject2))
        _ = try await converter.loadRaf(data: sections)
        #expect(await transport.fake.uploadedRAF == sections)
        await converter.disconnect()
    }

    @Test("The policy survives a workflow lease and a transaction wrapper")
    func forwarding() async throws {
        let other = ExternalRawTransport()
        let workflow = SharedCameraSession(transport: other)
        _ = try await workflow.withRAW { converter, _ in
            await #expect(throws: RawConvError.self) { try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
        }
        await workflow.close()
        let legacy = SharedPTPTransport(wrapping: other)
        let converter = FujiRawConverter(transport: legacy)
        _ = try await converter.connect()
        await #expect(throws: RawConvError.self) { try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
        #expect(await !other.fake.ops.contains(FujiRawConverter.Op.sendObjectInfo))
        await legacy.closeSession()

        let fake = FakeRawConvCamera()
        let session = SharedCameraSession(transport: fake)
        try await session.withRAW { converter, _ in
            _ = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
        }
        await session.close()
        #expect(await fake.uploadedRAF == FakeRawConvCamera.tinyRAF())
    }
}
