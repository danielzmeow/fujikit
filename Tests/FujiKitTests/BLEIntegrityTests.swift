import Foundation
import Testing
@testable import FujiKit

@Suite("Bluetooth transfer integrity")
struct BLEIntegrityTests {
    @Test("Out-of-order chunks, malformed trailers and post-final chunks cannot complete a backup")
    func order() async throws {
        let first = FileChunk.build(seq: 0, payload: Data([1]))
        let last = FileChunk.build(seq: 0xFFFF, payload: Data([3, 6, 0]))
        for chunks in [
            [first, FileChunk.build(seq: 2, payload: Data([2])), last],
            [first, FileChunk.build(seq: 0, payload: Data([2])), last],
            [last, first], [FileChunk.build(seq: 0xFFFF, payload: Data([0]))], []
        ] {
            let gatt = FakeGATT()
            await gatt.configure { $0.chunks = chunks }
            await #expect(throws: FujiBLEError.self) { _ = try await FujiBLEFlows.backupSettings(gatt) }
            #expect(await gatt.lastWrite?.1 == FujiBLE.transferResultError)
        }
        let gatt = FakeGATT()
        await #expect(throws: FujiBLEError.self) { _ = try await FujiBLEFlows.backupSettings(gatt, partialSize: 0) }
        #expect(await gatt.writes.isEmpty)
    }

    @Test("A matching serial alone does not authorize a different layout or unchecked wire bytes")
    func restoreIdentity() async throws {
        let body = FakeFujiBLECamera()
        _ = try await body.adoptRegisteredKey(timeout: .milliseconds(10))
        try await body.connect(pairing: false, timeout: .seconds(1))
        defer { body.disconnect() }
        let fresh = try await FujiBLEFlows.backupSettings(body)
        try BLEBackupPayload.validateRestore(fresh.data, matching: fresh)
        for index in [0x10, 0x34, 0x98, 0xA0] {
            var changed = fresh.data
            changed[index] ^= 1
            #expect(throws: FujiBLEError.self) { try BLEBackupPayload.validateRestore(changed, matching: fresh) }
        }
        var stale = fresh
        stale.header.serial = "other"
        #expect(throws: FujiBLEError.self) { try BLEBackupPayload.validate(stale) }
        var padded = fresh
        padded.wireData.append(0)
        #expect(throws: FujiBLEError.self) { try BLEBackupPayload.validate(padded) }
        var unchecked = fresh
        unchecked.checksumOK = nil
        #expect(throws: FujiBLEError.self) { try BLEBackupPayload.validateRestore(fresh.data, matching: unchecked) }
    }

    @Test("Malformed profiles or frame number collisions stop before a restore request")
    func profileBounds() async throws {
        let (_, profiles) = try BLERestoreTests.vectors()
        let file = Data(count: 600)
        let edits: [(inout FujiBLEFlows.RestoreProfile) -> Void] = [
            { $0.chunkSize = 0 }, { $0.chunkSize = 1 }, { $0.chunkSize = Int.max },
            { $0.seqStart = Int.max }, { $0.seqStart = 65534 }, { $0.lastSeq = 2 },
            { $0.gapMs = .infinity }, { $0.readyTimeout = 1e50 }, { $0.ackTimeout = -1 },
            { $0.setup = [.init(op: "write_u32", char: FujiBLE.filePartialSize, value: -1)] },
            { $0.setup = [.init(op: "write", char: FujiBLE.fileInformation, valueHex: "broken")] }
        ]
        for edit in edits {
            var p = profiles[1]
            edit(&p)
            let gatt = RestoreFakeGATT(profile: p)
            #expect(p.frames(file).isEmpty)
            await #expect(throws: FujiBLEError.self) { _ = try await FujiBLEFlows.restoreSettings(gatt, file: file, profile: p) }
            #expect(await gatt.writes.isEmpty)
        }
        #expect(FujiBLE.restoreFrames(file, chunk: 0).isEmpty)
        #expect(FujiBLE.restoreFrames(file, chunk: Int.max).isEmpty)
    }

    @Test("Verification rejects malformed slots and values instead of crashing or confirming a wrapped field")
    func slotIntegrity() async throws {
        let file = try FujiSettingsFile(bytes: syntheticSettings())
        let recipe = Recipe(name: "Check", filmSim: .provia, whiteBalance: .kelvin, kelvin: 5500)
        let target = LookPlacement(slot: 1, recipe: recipe)
        let applied = try file.applyingLooks([target], allowInferred: true).file
        let sliced = (Data([0]) + applied.data).dropFirst()
        #expect(BLESlotWriter.sameSlots(sliced, applied.data))
        #expect(throws: SettingsFileError.self) { try file.applyingLooks([target, target], allowInferred: true) }
        for slot in [Int.min, 0, 8, Int.max] {
            let bad = LookPlacement(slot: slot, recipe: recipe)
            #expect(!BLESlotWriter.verdict(bad, in: applied).isConfirmed)
            await #expect(throws: BLESlotWriter.WriteError.self) {
                _ = try await BLESlotWriter.check([bad], on: FakeFujiBLECamera(), timing: .immediate)
            }
        }
        var invalid = recipe
        invalid.kelvin = 5500 + 65536
        #expect(!applied.mismatches(slot: 1, against: invalid).isEmpty)
        #expect(throws: SettingsFileError.self) { try file.applyingLooks([.init(slot: 1, recipe: invalid)], allowInferred: true) }
        invalid.kelvin = 5500
        invalid.highlight = Double.greatestFiniteMagnitude
        #expect(throws: SettingsFileError.self) { try file.applyingLooks([.init(slot: 1, recipe: invalid)], allowInferred: true) }
        var bytes = file.bytes
        let offset = file.anchors[0] + FujiSettingsFile.nameRel
        bytes.replaceSubrange(offset..<(offset + 26), with: repeatElement(65, count: 26))
        let unterminated = try FujiSettingsFile(bytes: bytes)
        #expect(FujiSettingsFile.validate(original: file, patched: unterminated).contains { $0.contains("name field") })
    }

    @Test("A missing required completion value cannot trigger a success write")
    func missingCompletion() async throws {
        let (_, profiles) = try BLERestoreTests.vectors()
        let gatt = RestoreFakeGATT(profile: profiles[1])
        var profile = profiles[1]
        profile.completeChar = FujiBLE.backupState
        await #expect(throws: FujiBLEError.self) {
            _ = try await FujiBLEFlows.restoreSettings(gatt, file: Data(count: 500), profile: profile)
        }
        #expect(await !gatt.applied)
        #expect(await gatt.writes.allSatisfy { $0.0 != FujiBLE.fileTransferResult })
    }
}
