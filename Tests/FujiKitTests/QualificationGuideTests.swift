#if os(macOS)
import Foundation
import Testing
@testable import FujiKit
@testable import fuji

@Suite("Guided USB qualification (offline)")
@MainActor
struct QualificationGuideTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let flag = USBQualification.flag

    private func options(_ args: [String]) -> CLI.Options {
        CLI.Options(["qualify-guide"] + args + (args.contains("--resume") ? [] : ["--backups", root.path]))
    }

    private func record(in session: URL, _ name: String) throws -> USBQualification.Record {
        try USBQualification.Record.decode(Data(contentsOf: session.appendingPathComponent(name)))
    }

    private func pause(_ camera: FakePTPCamera) async throws -> URL {
        var answers = ["TEST", ""].makeIterator()
        let status = try await QualificationGuide.run(options([flag]), transport: camera, answer: { answers.next() })
        #expect(status == 2)
        let session = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        #expect(try record(in: session, "pending.json").result == .restartPending)
        #expect(await camera.closed)
        return session
    }

    @Test func readOnlyAndCancelledRunsNeverTouchSlotsOrFiles() async throws {
        for firmware in ["1.10", "1.33"] {
            let camera = FakePTPCamera(firmware: firmware)
            let check = try await QualificationGuide.run(options([]), transport: camera, answer: { "TEST" })
            #expect(check == 0)
            let cancel = try await QualificationGuide.run(options([flag]), transport: camera, answer: { nil })
            #expect(cancel == 2)
            #expect(await camera.writes.isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func invalidFlagsFailBeforeConnection() async throws {
        let camera = FakePTPCamera()
        for args in [["--resume", "folder"], ["--resume", flag], ["--rehearse", flag],
                     ["--rehearse", "--resume", "session"], [flag, "--dry-run"], [flag, "--out", "x"]] {
            do {
                _ = try await QualificationGuide.run(options(args), transport: camera, answer: { "TEST" })
                Issue.record("Unexpectedly accepted \(args)")
            } catch is CameraError {}
        }
        #expect(await !camera.opened)
    }

    @Test func realCLIRehearsalCannotBecomeEvidence() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let status = await CLI.run(["qualify-guide", "--rehearse", "--backups", root.path])
        #expect(status == 0)
        let parent = root.appendingPathComponent("rehearsal")
        let session = try #require(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
        let simulated = try record(in: session, "simulation.json")
        #expect(!simulated.supervised && simulated.checks.allPassed)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("backup.json.recovery.json").path))
        let fake = FakePTPCamera()
        let restore = CLI.Options(["restore", session.appendingPathComponent("backup.json").path, "--slot", "7", flag,
                                   "--record", session.appendingPathComponent("pending.json").path, "--backups", root.path])
        await #expect(throws: CameraError.self) { try await CLI.restore(restore, transport: fake) }
        #expect(await !fake.opened)
        #expect(try !record(in: session, "pending.json").supervised)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("record.json").path))
    }

    @Test func recoveryRequiresExactReceiptCameraAndExplicitLastSlot() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        let original = await camera.slots
        let session = try await pause(camera)
        let backup = session.appendingPathComponent("backup.json")
        let receipt = session.appendingPathComponent("backup.json.recovery.json")
        let attrs = try FileManager.default.attributesOfItem(atPath: receipt.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let saved = try Data(contentsOf: backup)
        let valid = try Data(contentsOf: receipt)
        let args = ["restore", backup.path, "--backups", root.path]
        let correct = CLI.Options(args + [flag, "--slot", "7"])
        let count = await camera.writes.count
        for extra in [[flag], [flag, "--slot", "1"], ["--slot", "7"]] {
            let options = CLI.Options(args + extra)
            await #expect(throws: CameraError.self) { try await CLI.restore(options, transport: camera) }
        }
        let other = RehearsalSlotCamera(firmware: "1.33")
        await #expect(throws: CameraError.self) { try await CLI.restore(correct, transport: other) }
        #expect(await other.log.isEmpty)
        await camera.configure { $0.firmware = "1.32" }
        await #expect(throws: CameraError.self) { try await CLI.restore(correct, transport: camera) }
        await camera.configure { $0.firmware = "1.33" }
        try (saved + Data(" ".utf8)).write(to: backup)
        await #expect(throws: CameraError.self) { try await CLI.restore(correct, transport: camera) }
        try saved.write(to: backup)
        try Data("{".utf8).write(to: receipt)
        let fallback = CLI.Options(args + [flag, "--slot", "7", "--record", session.appendingPathComponent("pending.json").path])
        await #expect(throws: CameraError.self) { try await CLI.restore(fallback, transport: camera) }
        for (field, value) in ["target": "C1", "session": "different", "model": "X-T5", "firmware": "1.32",
                               "backupSHA256": "different", "format": "unknown", "supervised": "false"] {
            var changed = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
            changed[field] = value
            try JSONSerialization.data(withJSONObject: changed, options: [.sortedKeys]).write(to: receipt)
            await #expect(throws: CameraError.self) { try await CLI.restore(correct, transport: camera) }
        }
        #expect(await camera.writes.count == count)
        try valid.write(to: receipt)
        try await CLI.restore(correct, transport: camera)
        #expect(await camera.slots == original)
        #expect(await camera.writes.dropFirst(count).filter { $0.propID == FujiProp.name }.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("slots-before-restore-") })
        #expect(CameraCompatibility.usbWriteStatus(model: "X100VI", firmware: "1.33") == .readOnly)
    }

    @Test func legacyRecoveryBindsTheNativeRecordToTheSameBankAndSession() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        let original = await camera.slots
        let session = try await pause(camera)
        try FileManager.default.removeItem(at: session.appendingPathComponent("backup.json.recovery.json"))
        let path = session.appendingPathComponent("pending.json")
        let good = try record(in: session, "pending.json")
        let args = ["restore", session.appendingPathComponent("backup.json").path, "--backups", root.path, flag, "--slot", "7"]
        let missing = CLI.Options(args)
        let supplied = CLI.Options(args + ["--record", path.path])
        let count = await camera.writes.count
        await #expect(throws: CameraError.self) { try await CLI.restore(missing, transport: camera) }
        for key in ["target", "supervised", "backup", "host", "transport", "tool", "model", "version", "digest", "completed"] {
            var bad = good
            switch key {
            case "target": bad.target = "malformed"
            case "supervised": bad.supervised = false
            case "backup": bad.backupBeforeWrite = false
            case "host": bad.host = QualifyCLI.host(true)
            case "transport": bad.transport = "bluetooth"
            case "tool": bad.tool = "other"
            case "model": bad.model = "X-T5"
            case "version": bad.firmware = "1.32"
            case "digest": bad.backupSHA256 = String(repeating: "0", count: 64)
            default: bad.result = .qualified
            }
            try bad.jsonData().write(to: path)
            await #expect(throws: CameraError.self) { try await CLI.restore(supplied, transport: camera) }
        }
        #expect(await camera.writes.count == count)
        try good.jsonData().write(to: path)
        try await CLI.restore(supplied, transport: camera)
        #expect(await camera.slots == original)
    }

    @Test func receiptFailureStopsBeforeAnyContentWrite() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = FakePTPCamera()
        let camera = FujiCamera(transport: fake, timing: .immediate)
        try await camera.connect()
        let path = root.appendingPathComponent("backup.json").path
        try QualifyCLI.keepPrivate(Data([1]), path + ".recovery.json")
        do {
            _ = try await USBQualification.run(camera, qualifyUnverifiedFirmware: true, host: QualifyCLI.host(false)) { backup, bytes in
                try QualificationRecovery.save(backup, bytes: bytes, at: path, rehearse: false)
                return path
            }
            Issue.record("Qualification started without a recovery receipt")
        } catch {
            #expect(FileManager.default.fileExists(atPath: path))
            #expect(try Data(contentsOf: URL(fileURLWithPath: path + ".recovery.json")) == Data([1]))
        }
        #expect(await fake.writes.allSatisfy { $0.propID == FujiProp.slot })
    }

    @Test func resumedTestRestoresTheCameraWithPrivateBackupAndRedactedRecord() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        await camera.configure { $0.seed(slot: 7, recipe: Recipe(name: "PrivateName", filmSim: .astia)) }
        let before = await camera.slots
        let session = try await pause(camera)
        let args = options(["--resume", session.path, flag])
        let backupURL = session.appendingPathComponent("backup.json")
        let file = try FileManager.default.attributesOfItem(atPath: backupURL.path)
        #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let backup = try SlotBackup.decode(Data(contentsOf: backupURL))
        #expect(backup.slots.last?.name == "PrivateName")
        #expect(await camera.slots != before)
        let result = try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        #expect(result == 0)
        #expect(await camera.slots == before)
        let record = try record(in: session, "record.json")
        #expect(record.result == .qualified && record.checks.allPassed && record.coverage != nil)
        let publicText = String(decoding: try record.jsonData(), as: UTF8.self)
        let serial = try #require(backup.serial)
        #expect(!publicText.contains("PrivateName") && !publicText.contains(serial) && !publicText.contains(root.path))
        let count = await camera.writes.count
        await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        }
        #expect(await camera.writes.count == count)
        #expect(CameraCompatibility.usbWriteStatus(model: "X100VI", firmware: "1.33") == .readOnly)
    }

    @Test func wrongSerialFirmwareAndChangedBackupAreRefusedWithoutRestoring() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        let session = try await pause(camera)
        let args = options(["--resume", session.path, flag])
        let count = await camera.writes.count
        let other = RehearsalSlotCamera(firmware: "1.33") // Same model and firmware, different serial.
        let mismatch = await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: other, answer: { "RESTARTED" })
        }
        #expect(mismatch?.reason.contains("same camera and firmware") == true)
        #expect(await other.log.isEmpty)
        await camera.configure { $0.firmware = "1.32" }
        await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        }
        await camera.configure { $0.firmware = "1.33" }
        let path = session.appendingPathComponent("backup.json")
        try (Data(contentsOf: path) + Data(" ".utf8)).write(to: path)
        await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        }
        #expect(await camera.writes.count == count)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("finish.started").path))
    }

    @Test(arguments: [7, 3])
    func editsWhilePausedStopBeforeRestoringAnySlot(_ slot: Int) async throws {
        let test = QualificationGuideTests()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let camera = FakePTPCamera()
        let session = try await test.pause(camera)
        await camera.configure { $0.seed(slot: slot, recipe: Recipe(name: "Edited", filmSim: .velvia)) }
        let edited = await camera.slots
        let count = await camera.writes.count
        let args = options(["--resume", session.path, flag])
        let result = try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        #expect(result == 3)
        #expect(await camera.slots == edited)
        #expect(await camera.writes.dropFirst(count).allSatisfy { $0.propID == FujiProp.slot })
        let failed = try record(in: session, "failed.json")
        #expect(failed.checks.restartPersistence.result == .failed)
        #expect(failed.checks.exactRestore.result == .notRun && failed.result == .notQualified)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("record.json").path))
    }

    @Test func disconnectDuringFinalRestoreCannotReuseInitialPass() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        let session = try await pause(camera)
        // Seven cursor selects read the slots. Then lose USB selecting the target for restore.
        await camera.configure { $0.disconnectOnWrite = $0.writes.count + 8 }
        let args = options(["--resume", session.path, flag])
        let result = try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        #expect(result == 3)
        let failed = try record(in: session, "failed.json")
        #expect(failed.checks.restartPersistence.result == .passed)
        #expect(failed.checks.exactRestore.result == .failed && failed.result == .notQualified)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("record.json").path))
    }
}
#endif
