import Foundation
import Testing
@testable import FujiKit

@Suite("Slot load parity between the public mock and the PTP adapter")
struct SlotLoadParityTests {
    private func xt4Links() async -> [any CameraLinking] {
        let ptp = FakePTPCamera()
        await ptp.configure {
            $0.model = "FUJIFILM X-T4"
            $0.firmware = "2.12"
            $0.rejectProps = [FujiProp.smoothSkin]
            $0.rejectReadProps = [FujiProp.imageSize, FujiProp.imageQuality, FujiProp.smoothSkin,
                                  FujiProp.lensModulationOptimiser, FujiProp.colorSpace]
        }
        return [
            MockCameraLink(model: "FUJIFILM X-T4", firmware: "2.12", searchDelay: .zero, perSlot: .zero),
            CameraLink(transport: ptp, timing: .immediate),
        ]
    }

    @Test func invalidLookAnywhereStopsBeforeBackup() async throws {
        let supported = Recipe(name: "Supported", filmSim: .classicNeg)
        let invalid = [Recipe(name: "Unsupported", filmSim: .realaAce),
                       Recipe(name: "Unsupported", filmSim: .nostalgicNeg),
                       Recipe(name: "Out of range", filmSim: .classicNeg, color: 5)]
        for link in await xt4Links() {
            let original = try await link.readSlots()
            for look in invalid {
                await #expect(throws: CameraError.self) {
                    try await link.load(placements: [.init(slot: 2, recipe: supported), .init(slot: 7, recipe: look)],
                        protectedSlots: [], onBackup: { _ in Issue.record("Invalid plan reached backup") },
                        onSlot: { _ in Issue.record("Invalid plan reached write") })
                }
            }
            let after = try await link.readSlots()
            #expect(original.slots == after.slots)
            await link.disconnect()
        }
    }

    @Test func unsortedDestinationsRetainTheirRecipesAndSkipUnsupportedProperties() async throws {
        for link in await xt4Links() {
            let order = LockedValue<[Int]>([])
            let report = try await link.load(placements: [
                .init(slot: 7, recipe: Recipe(name: "Seven", filmSim: .classicNeg)),
                .init(slot: 2, recipe: Recipe(name: "Two", filmSim: .provia)),
            ], protectedSlots: [1], onBackup: { bank in
                #expect(bank.slots.map(\.slot) == [2, 7])
                #expect(bank.slots.allSatisfy { !$0.rawProps.contains { $0.id == FujiProp.smoothSkin } })
            }, onSlot: { order.value.append($0.slot) })
            #expect(order.value == [2, 7])
            #expect(report.slots.map(\.name) == ["Two", "Seven"])
            #expect(report.isClean)
            #expect(!report.slots.flatMap(\.written).contains { $0.propID == FujiProp.smoothSkin })
            let after = try await link.readSlots()
            #expect(after.slots[6].name == "Seven" && after.slots[1].name == "Two")
            await link.disconnect()
        }
    }

    @Test func unversionedMocksStillAllowFictionalBodiesButValidateKnownModels() async throws {
        let custom = MockCameraLink(model: "My Simulator", searchDelay: .zero, perSlot: .zero)
        let demo = Recipe(name: "Test", filmSim: .realaAce)
        let result = try await custom.load(looks: [demo])
        #expect(result.isClean)
        let xt4 = MockCameraLink(model: "X-T4", searchDelay: .zero, perSlot: .zero)
        await #expect(throws: CameraError.self) { try await xt4.load(looks: [demo]) }
        #expect(xt4.slots.isEmpty)
    }

    @Test func throwingBackupStopsBothAdapters() async throws {
        for link in await xt4Links() {
            let initial = try await link.readSlots()
            await #expect(throws: CameraError.invalid("Backup failed")) {
                try await link.load(placements: [.init(slot: 7, recipe: Recipe(name: "Seven", filmSim: .classicNeg))],
                    protectedSlots: [], onBackup: { _ in throw CameraError.invalid("Backup failed") },
                    onSlot: { _ in Issue.record("Write followed a failed backup") })
            }
            let after = try await link.readSlots()
            #expect(initial.slots == after.slots)
            await link.disconnect()
        }
    }
}
