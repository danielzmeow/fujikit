import Foundation
import Testing
@testable import FujiKit

@Suite("Portable RAW conversion trace")
struct RawProtocolTests {
    private struct Trace: Decodable {
        struct Patch: Decodable {
            let offset: Int
            let bytesHex: String
        }
        let schema, evidence, model, rafPrefixASCII, objectInfoHex, profileHeaderHex, existingHandle: String
        let rafBytes, profileBytes, profileParameterOffset: Int
        let profileInt32LE: [Int32]
        let secondLookPatch: Patch
        let startHex, renderHandles, commandsAfterConnect: [String]
    }

    @Test("One upload, unchanged preview, Classic Chrome full request and only new handles eligible for cleanup")
    func trace() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let trace = try JSONDecoder().decode(Trace.self, from: Data(contentsOf: root.appendingPathComponent("conformance/raw-usb.v1.json")))
        #expect(trace.schema == "fujikit.raw-usb.v1")
        #expect(trace.evidence == "synthetic")
        var config = FakeRawConvCamera.Config()
        config.pollsUntilReady = 0
        config.listUploadedRAF = true
        let fake = FakeRawConvCamera(config: config)
        let converter = FujiRawConverter(transport: fake)
        let info = try await converter.connect()
        #expect(info.model == trace.model)
        let skip = await fake.commands.count
        let raf = FakeRawConvCamera.tinyRAF(model: trace.model, size: trace.rafBytes)
        let prefix = Data(trace.rafPrefixASCII.utf8)
        #expect(raf == prefix + Data(count: trace.rafBytes - prefix.count))
        let loaded = try await converter.loadRaf(data: raf)
        let base = loaded.profile.bytes
        #expect(base.count == trace.profileBytes)
        let headerLength = trace.profileHeaderHex.count / 2
        #expect(base.prefix(headerLength).hexString.lowercased() == trace.profileHeaderHex)
        #expect(base[headerLength ..< trace.profileParameterOffset].allSatisfy { $0 == 0 })
        let fields = trace.profileInt32LE.reduce(into: Data()) { $0.append(PTPPack.u32(UInt32(bitPattern: $1))) }
        #expect(base.dropFirst(trace.profileParameterOffset) == fields)

        let first = try await converter.render(profile: loaded.profile, start: .zero)
        let (second, _) = try await converter.render(RenderSettings(filmSim: .classicChrome), start: .one)
        for render in [first, second] {
            #expect(render.staleHandles.map { String(format: "%08X", $0) } == [trace.existingHandle])
            #expect(!render.cleanupUnconfirmed)
        }
        let commands = await fake.commands.dropFirst(skip)
        let actual = commands.map { command in
            ([String(format: "%04X", command.op)] + command.params.map { String(format: "%08X", $0) }).joined(separator: " ")
        }
        #expect(actual == trace.commandsAfterConnect)
        let upload = try #require(commands.first { $0.op == FujiRawConverter.Op.sendObjectInfo }?.dataOut)
        #expect(upload.hexString.lowercased() == trace.objectInfoHex)
        #expect(await fake.uploadedRAF == raf)
        let profiles = await fake.renderedProfiles
        try #require(profiles.count == 2)
        #expect(profiles[0] == base)
        let edit = trace.secondLookPatch
        let area = edit.offset ..< edit.offset + edit.bytesHex.count / 2
        #expect(profiles[1][area].hexString.lowercased() == edit.bytesHex)
        var restored = profiles[1]
        restored.replaceSubrange(area, with: base[area])
        #expect(restored == base)
        let starts = commands.filter { $0.params == [0xD183] }.compactMap { $0.dataOut?.hexString.lowercased() }
        #expect(starts == trace.startHex)
        let deletes = await fake.deletedHandles
        #expect(deletes.map { String(format: "%08X", $0) } == trace.renderHandles)
        await converter.disconnect()
    }
}
