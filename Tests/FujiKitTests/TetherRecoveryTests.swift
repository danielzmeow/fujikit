import Foundation
import Testing
@testable import FujiKit

@Suite("Recover a simulated tethered pair")
struct TetherRecoveryTests {
    private func destination() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func checkReadOnly(_ camera: FakeTetherCamera, since start: Int) async {
        let later = await camera.operations.dropFirst(start)
        #expect(!later.isEmpty)
        #expect(Set(later).isSubset(of: [PTP.Op.getObjectHandles, PTP.Op.getObjectInfo, PTP.Op.getObject]))
        #expect(await camera.releases.filter { $0 == LiveRelease.fullPressReleaseHalf }.count == 1)
        #expect(await camera.priority == .camera)
        #expect(await camera.closed)
        #expect(await !camera.halfPressed)
    }

    @Test("Lost reply and interrupted download recover exactly once",
          arguments: [FakeTetherCamera.Scenario.releaseReplyLost, .truncatedDownload])
    func retrieve(_ scenario: FakeTetherCamera.Scenario) async throws {
        let camera = FakeTetherCamera(scenario: scenario)
        let folder = destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        let failure: TetherError = scenario == .releaseReplyLost ? .releaseUnconfirmed : .invalidFile
        await #expect(throws: failure) { try await FujiTether.rehearse(into: folder, using: camera) }
        #expect(await camera.canRecover)
        let start = await camera.operations.count
        let frame = try await FujiTether.recover(into: folder, using: camera)
        #expect(frame.alreadyThere == 1)
        try #require(frame.saved.map(\.handle) == [0x1000, 0x1001])
        #expect(try Data(contentsOf: frame.saved[0].url) == FakeRawConvCamera.tinyRAF(model: "GFX100S"))
        #expect(try Data(contentsOf: frame.saved[1].url) == FakeRawConvCamera.Config().renderBytes)
        #expect(await !camera.canRecover)
        #expect(await camera.framesShot == 1)
        #expect(await camera.handlesInCamera == [0x42, 0x1000, 0x1001])
        await #expect(throws: TetherRecoveryError.notPending) {
            try await FujiTether.recover(into: folder, using: camera)
        }
        await #expect(throws: TetherError.alreadyUsed) {
            try await FujiTether.rehearse(into: folder, using: camera)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        await checkReadOnly(camera, since: start)
    }

    @Test("Uncertain release never invents missing files or accepts a changed baseline",
          arguments: [FakeTetherCamera.Scenario.releaseBusy, .incompletePair, .unexpectedObject,
                      .baselineChanged, .corruptJPEG])
    func reject(_ scenario: FakeTetherCamera.Scenario) async throws {
        let camera = FakeTetherCamera(scenario: scenario)
        let folder = destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        await #expect(throws: TetherError.self) { try await FujiTether.rehearse(into: folder, using: camera) }
        let start = await camera.operations.count
        let failure: TetherError = switch scenario {
        case .releaseBusy, .incompletePair: .incompletePair
        case .corruptJPEG: .invalidFile
        default: .invalidHandles
        }
        await #expect(throws: failure) { try await FujiTether.recover(into: folder, using: camera) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(await camera.framesShot == (scenario == .releaseBusy ? 0 : 1))
        if scenario != .corruptJPEG { #expect(await camera.downloads.isEmpty) }
        await checkReadOnly(camera, since: start)
    }

    @Test("Unused camera, pre-release error and successful publication never authorize recovery")
    func noCheckpoint() async throws {
        let folder = destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        let camera = FakeTetherCamera()
        await #expect(throws: TetherRecoveryError.notPending) {
            try await FujiTether.recover(into: folder, using: camera)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        _ = try await FujiTether.rehearse(into: folder, using: camera)
        let failed = FakeTetherCamera(scenario: .focusFailed)
        await #expect(throws: TetherError.focusFailed) {
            try await FujiTether.rehearse(into: folder, using: failed)
        }
        for body in [camera, failed] {
            #expect(await !body.canRecover)
            await #expect(throws: TetherRecoveryError.notPending) {
                try await FujiTether.recover(into: folder, using: body)
            }
        }
    }

    @Test("Cancellation before release cannot arm a retry. Later cancellation leaves the same pair.",
          arguments: [FujiTether.Stage.releasing, .waitingForFiles, .downloading, .saving])
    func cancelled(_ stop: FujiTether.Stage) async throws {
        let camera = FakeTetherCamera()
        let folder = destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = Task {
            try await FujiTether.rehearse(into: folder, using: camera) { stage in
                if stage == stop { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(await camera.canRecover == (stop != .releasing))
        if stop == .releasing { return }
        let start = await camera.operations.count
        let retry = Task {
            try await FujiTether.recover(into: folder, using: camera) { stage in
                if stage == .saving { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await retry.value }
        #expect(await camera.canRecover)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        _ = try await FujiTether.recover(into: folder, using: camera)
        await checkReadOnly(camera, since: start)
    }

    @Test("A bad output path keeps the retry. Concurrent clients publish only one pair.")
    func exclusive() async throws {
        let camera = FakeTetherCamera(scenario: .releaseReplyLost)
        let folder = destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        await #expect(throws: TetherError.releaseUnconfirmed) {
            try await FujiTether.rehearse(into: folder, using: camera)
        }
        let start = await camera.operations.count
        // Hold the read-only lease to check contention without relying on task scheduling.
        _ = try await camera.beginRecovery()
        #expect(await !camera.canRecover)
        await #expect(throws: TetherRecoveryError.inProgress) {
            try await FujiTether.recover(into: folder, using: camera)
        }
        #expect(await camera.command(PTP.Op.setDevicePropValue).code == PTP.Response.sessionNotOpen)
        #expect(await camera.command(FakeTetherCamera.initiateCapture).code == PTP.Response.sessionNotOpen)
        #expect(await camera.operations.count == start)
        await camera.endRecovery(published: false)
        let obstacle = folder.appendingPathComponent("existing")
        let original = Data("keep".utf8)
        try original.write(to: obstacle, options: .withoutOverwriting)
        await #expect(throws: (any Error).self) { try await FujiTether.recover(into: obstacle, using: camera) }
        #expect(try Data(contentsOf: obstacle) == original)
        #expect(await camera.canRecover)
        let successes = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    do {
                        _ = try await FujiTether.recover(into: folder, using: camera)
                        return 1
                    } catch TetherRecoveryError.notPending, TetherRecoveryError.inProgress { return 0 }
                }
            }
            var total = 0
            for try await count in group { total += count }
            return total
        }
        #expect(successes == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        await checkReadOnly(camera, since: start)
    }
}
