#if os(macOS)
import Foundation
import Testing
@testable import FujiKit
@testable import fuji

@Suite("Single-file RAW export", .timeLimit(.minutes(1)))
struct RawExportTests {
    private enum Failure: CaseIterable, Sendable {
        case occupied, download, cleanup, none
    }

    @Test("Store and camera failures stay distinct, and no ambiguous result advances the queue", arguments: Failure.allCases)
    @MainActor private func export(_ failure: Failure) async throws {
        let root = try TempDir.make("raw-export")
        defer { try? FileManager.default.removeItem(at: root) }
        let raf = root.appendingPathComponent("One.RAF")
        try FakeRawConvCamera.tinyRAF().write(to: raf)
        let output = root.appendingPathComponent("One__unchanged.REHEARSAL.jpg")
        let args = ["rawconv", raf.path, "--out", root.path, "--rehearse", "--repeat", "2", "--poll-ms", "1"]
        var config = FakeRawConvCamera.Config()
        config.pollsUntilReady = 0
        switch failure {
        case .occupied: try Data("mine".utf8).write(to: output)
        case .download: config.timeoutOn = FujiRawConverter.Op.getObject
        case .cleanup: config.refuseOps.insert(FujiRawConverter.Op.deleteObject)
        case .none: break
        }
        let camera = FakeRawConvCamera(config: config)
        do {
            try await RawConvCLI.run(args, rehearsalCamera: camera)
            #expect(failure == .none)
        } catch {
            #expect(failure != .none)
        }
        let bytes = try Data(contentsOf: root.appendingPathComponent("renders.json"))
        let receipt = try JSONDecoder().decode(RenderManifest.self, from: bytes)
        #expect(await camera.closed)
        #expect(await camera.ops.filter { $0 == FujiRawConverter.Op.sendObject2 }.count == 1)
        #expect(await camera.renderedProfiles.count == (failure == .none ? 2 : 1))
        #expect(receipt.variants.count == (failure == .none ? 2 : 1))
        #expect((receipt.aborted == nil) == (failure == .none))
        #expect((receipt.variants.first?.error == nil) == (failure == .none))
        let deletes = await camera.ops.filter { $0 == FujiRawConverter.Op.deleteObject }.count
        switch failure {
        case .occupied:
            #expect(deletes == 0)
            #expect(try Data(contentsOf: output) == Data("mine".utf8))
            #expect(receipt.variants.first?.file == nil)
        case .download:
            #expect(deletes == 0)
            #expect(!FileManager.default.fileExists(atPath: output.path))
            #expect(receipt.variants.first?.file == nil)
        case .cleanup, .none:
            #expect(deletes == (failure == .none ? 2 : 1))
            #expect(try Data(contentsOf: output) == config.renderBytes)
            #expect(receipt.variants.allSatisfy { $0.file == output.lastPathComponent && $0.sha256 != nil })
            if failure == .cleanup { #expect(receipt.aborted?.contains("cleanup") == true) }
        }
    }

    @Test("Never discard a timing repeat whose bytes differ or whose original disappeared")
    func repeatStorage() throws {
        let root = try TempDir.make("raw-repeat")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try #require(try DevelopBatch.Output(root, creating: true))
        let config = FakeRawConvCamera.Config()
        try folder.saveNew(config.renderBytes, as: "first.jpg")
        #expect(try folder.saveRender(config.renderBytes, as: "identical.jpg", reusing: "first.jpg") == "first.jpg")
        #expect(try folder.saveRender(config.thumbBytes, as: "changed.jpg", reusing: "first.jpg") == "changed.jpg")
        #expect(try folder.saveRender(config.renderBytes, as: "fresh.jpg", reusing: "missing.jpg") == "fresh.jpg")
        #expect(try folder.read("changed.jpg", limit: config.thumbBytes.count) == config.thumbBytes)
        #expect(try folder.read("fresh.jpg", limit: config.renderBytes.count) == config.renderBytes)
        #expect(try folder.read("identical.jpg", limit: config.renderBytes.count) == nil)
    }
}
#endif
