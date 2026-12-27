import Foundation
import Testing
@testable import FujiKit
#if os(macOS)
@testable import fuji
#endif

@Suite("Slot identity and qualification privacy")
struct SlotIdentityTests {
    @Test @MainActor func whitespaceCannotIdentifyAnUndoOrSettingsBackup() async throws {
        let camera = FujiCamera(transport: FakePTPCamera(firmware: "1.32"), timing: .immediate)
        try await camera.connect()
        let backup = try await camera.backup()
        for field in ["model", "serial", "firmware"] {
            var invalid = backup
            switch field {
            case "model": invalid.model = " "
            case "firmware": invalid.firmware = "\n"
            default: invalid.serial = " \t "
            }
            #expect(throws: CameraError.self) { try invalid.requireSameCamera(as: invalid) }
            #if os(macOS)
            #expect(throws: CameraError.self) { try CLI.requireUndo(invalid, for: [1]) }
            #endif
        }
        let identity = BackupIdentity(model: "X100VI", serial: "\t ")
        #expect(!identity.isSameCamera(as: identity))
        var settings = Data(count: 0xA9)
        settings.replaceSubrange(0..<16, with: FujiCamera.settingsMagic)
        settings.replaceSubrange(0x14..<0x1A, with: "X100VI".utf8)
        settings.replaceSubrange(0x34..<0x3C, with: "        ".utf8)
        settings.replaceSubrange(0x98..<0x9C, with: PTPPack.u32(0xA8))
        settings.replaceSubrange(0xA0..<0xA4, with: PTPPack.u32(1))
        #expect(throws: CameraError.self) { try FujiCamera.restoreHeader(settings) }
    }

    @Test func cameraLinkStopsBeforeSavingOrWritingWithABlankSerial() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.configure { $0.serialNumber = "   " }
        let link = CameraLink(transport: fake, timing: .immediate)
        await #expect(throws: CameraError.self) {
            try await link.load(placements: [.init(slot: 7, recipe: USBQualification.testLook)]) { _ in
                Issue.record("A blank serial reached the backup callback")
            }
        }
        #expect(await fake.writes.allSatisfy { $0.propID == FujiProp.slot })
    }

    @Test func failedEvidenceOmitsPrivateNamesPropertyBytesAndTransportDetails() async throws {
        let fake = FakePTPCamera()
        await fake.configure {
            $0.slots[7]?[FujiProp.name] = PTPPack.string("OwnerSecret")
            $0.ignoreWrites = [FujiProp.highlight]
            $0.writeSideEffects[FujiProp.clarity] = [FujiProp.name: PTPPack.string("ChangedSecret")]
        }
        let camera = FujiCamera(transport: fake, timing: .immediate)
        try await camera.connect()
        var record = try await USBQualification.run(camera, qualifyUnverifiedFirmware: true, host: "test") { _, _ in "memory" }.record
        #expect(record.result == .notQualified)
        #expect(record.checks.exactRestore.result == .failed)
        #expect(record.checks.readback.detail.contains("0xd19d"))
        USBQualification.stopped(&record, CameraError.transport("/private/SyntheticSecret"))
        let json = String(decoding: try record.jsonData(), as: UTF8.self)
        #expect(!json.contains("OwnerSecret") && !json.contains("ChangedSecret"))
        #expect(!json.contains("SyntheticSecret"))
        #expect(!json.contains("wrote fbff"))
    }
}
