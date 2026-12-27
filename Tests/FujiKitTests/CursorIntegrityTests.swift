import Foundation
import Testing
@testable import FujiKit

// Simulate the camera or another client changing the edit target after an acknowledged write.
private actor MovingCursor: PTPTransport {
    let body = FaultInjectingPTPTransport()
    func open(timeout: Duration) async throws { await body.open(timeout: timeout) }
    func close() async { await body.close() }
    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        let result = try await body.transact(op, params: params, dataOut: dataOut, timeout: timeout)
        if op == PTP.Op.setDevicePropValue && params == [UInt32(FujiProp.name)] {
            _ = try await body.command(op, [UInt32(FujiProp.slot)], sending: PTPPack.u16(1))
        }
        return result
    }
}

@Suite("Slot transaction integrity")
struct CursorIntegrityTests {
    @Test func driftAfterNameStopsEverySetting() async throws {
        let transport = MovingCursor()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        let before = await transport.body.slots[1]
        await #expect(throws: CameraError.self) {
            try await camera.writeSlot(3, recipe: Recipe(name: "Test", filmSim: .velvia), verify: false)
        }
        #expect(await transport.body.slots[1] == before)
        let writes = await transport.body.writes.filter { $0.propID != FujiProp.slot }
        #expect(writes.map(\.propID) == [FujiProp.name])
    }

    @Test func overlappingCursorSelectionRefused() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .init(slotSettle: .milliseconds(200), writeGap: .zero))
        try await camera.connect()
        let first = Task { try await camera.selectSlot(4) }
        for _ in 0..<100 where await transport.selected != 4 { try await Task.sleep(for: .milliseconds(1)) }
        await #expect(throws: CameraError.self) { try await camera.selectSlot(1) }
        await #expect(throws: CameraError.self) { try await camera.writeProp(FujiProp.slot, PTPPack.u16(2)) }
        try await first.value
        #expect(await transport.selected == 4)
        try await camera.selectSlot(3)
        #expect(await transport.selected == 3)
    }

    @Test func restorePreflightsEverySlotAndRecipe() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        let valid = try await camera.readSlot(1)
        var second = valid
        second.slot = 2
        second.props.removeAll()
        let invalid = second
        let writes = await transport.writes.count
        await #expect(throws: CameraError.self) { try await camera.restore([valid, invalid]) }
        await #expect(throws: CameraError.self) { try await camera.restore([valid, valid]) }
        await #expect(throws: CameraError.self) {
            try await camera.writeSlot(1, recipe: Recipe(name: "Bad", filmSim: .provia, shadow: .nan))
        }
        #expect(await transport.writes.count == writes)
        try await camera.selectSlot(2)
    }

    @Test func numericOverflowNeverProducesAPartialPlan() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        for value in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            #expect(throws: LiveCodecError.self) { try LiveExposure.aperture(value) }
            var preset = PresetValues()
            preset.clarity = value
            #expect(SlotEncoder.plan(slot: 1, name: "x", values: preset).isEmpty)
            await #expect(throws: CameraError.self) { try await camera.writeSlot(1, name: "x", values: preset) }
        }
        var preset = PresetValues()
        preset.colorChrome = .max
        #expect(SlotEncoder.presetProps(preset).isEmpty)
        #expect(await transport.writes.isEmpty)
    }

    @Test func changesAfterBackupBlockBothLoadAndRestore() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        let before = try await camera.readSlot(2)
        try await camera.renameSlot(2, to: "Newer")
        let count = await transport.writes.count
        await #expect(throws: CameraError.self) {
            try await camera.writeChecked(before, recipe: Recipe(name: "Old", filmSim: .velvia))
        }
        await #expect(throws: CameraError.self) {
            try await camera.restore([before], checking: [before])
        }
        #expect(await transport.writes.dropFirst(count).allSatisfy { $0.propID == FujiProp.slot })
    }

    @Test func ignoredRenameIsNotSuccess() async throws {
        let transport = FaultInjectingPTPTransport(ignoreWrites: [FujiProp.name])
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        await #expect(throws: CameraError.self) { try await camera.renameSlot(4, to: "Renamed") }
        await #expect(throws: CameraError.self) { try await camera.renameSlot(4, to: "A\0B") }
    }
}
