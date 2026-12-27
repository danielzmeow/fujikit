#if os(macOS)
import Foundation
import FujiKit

/// A private link to one exact pre-write backup, even if USB drops before a record is saved.
/// Owner-controlled files guard against mix-ups. They cannot authenticate a hardware run.
struct QualificationRecovery: Encodable {
    let format = "fujikit.usb-qualification-recovery.v1"
    let supervised = true
    let session: String
    let backupSHA256: String
    let model: String
    let firmware: String
    let target: String

    private init(_ backup: SlotBackup, bytes: Data) throws {
        try USBQualification.requireRestorableBank(backup, target: backup.slots.count)
        guard let firmware = BLESlotWriter.normalizeFirmware(backup.firmware), !backup.at.isEmpty,
              try SlotBackup.decode(bytes) == backup else {
            throw CameraError.invalid("Incomplete qualification backup. No slots changed.")
        }
        // The digest also binds the private serial, raw firmware string, time and complete slot bank.
        self.session = backup.at
        self.backupSHA256 = USBQualification.sha256(bytes)
        self.model = backup.model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.firmware = firmware
        self.target = "C\(backup.slots.count)"
    }

    private func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func save(_ backup: SlotBackup, bytes: Data, at path: String, rehearse: Bool) throws {
        try QualifyCLI.keepPrivate(bytes, path)
        guard !rehearse, CameraCompatibility.usbWriteStatus(model: backup.model, firmware: backup.firmware) == .readOnly else { return }
        let receipt = try QualificationRecovery(backup, bytes: bytes)
        try QualifyCLI.keepPrivate(receipt.encoded(), path + ".recovery.json")
    }

    /// A native checkpoint may predate receipts. Rehearsals and third-party reports cannot resume a native run.
    static func checkRecord(_ record: USBQualification.Record, backup: SlotBackup, bytes: Data) throws {
        let expected = try QualificationRecovery(backup, bytes: bytes)
        let native = (record.tool == "fuji qualify-usb" && record.operatorNote == "the camera's owner, running fuji qualify-usb with the camera attached")
            || (record.tool == "fuji qualify-guide" && record.operatorNote == "Owner-supervised USB test with explicit confirmation in fuji qualify-guide.")
        guard native, record.supervised, record.backupBeforeWrite, record.schemaVersion == USBQualification.schema,
              record.transport == "usb", record.host.wholeMatch(of: /macOS [0-9]+\.[0-9]+\.[0-9]+/) != nil,
              record.model == expected.model, record.firmware == expected.firmware,
              record.profile == "\(expected.model.filter { !$0.isWhitespace })-\(expected.firmware)",
              record.backupSHA256 == expected.backupSHA256, record.target == expected.target else {
            throw CameraError.invalid("Expected the matching supervised native USB qualification record. No slots changed.")
        }
    }

    static func check(_ backup: SlotBackup, bytes: Data, path: String, slot: Int?, recordPath: String?) throws {
        guard slot == backup.slots.count else {
            throw CameraError.invalid("Qualification recovery requires --slot \(backup.slots.count), the tested slot only. No slots changed.")
        }
        let expected = try QualificationRecovery(backup, bytes: bytes)
        let file = URL(fileURLWithPath: path + ".recovery.json")
        do {
            // Compare the exact canonical bytes. Reject malformed, duplicate, missing or extra fields.
            guard try Data(contentsOf: file) == expected.encoded() else {
                throw CameraError.invalid("The private recovery receipt does not match this backup. No slots changed.")
            }
        } catch CocoaError.fileReadNoSuchFile {
            guard recordPath != nil else {
                throw CameraError.invalid("Missing private recovery receipt. For an older interrupted test supply the matching --record. Otherwise recover manually. See docs/QUALIFICATION-GUIDE.md.")
            }
        }
        if let recordPath {
            let data = try Data(contentsOf: URL(fileURLWithPath: (recordPath as NSString).expandingTildeInPath))
            let record = try USBQualification.Record.decode(data)
            try checkRecord(record, backup: backup, bytes: bytes)
            guard !record.verifiedBeforeRun, record.result != .qualified else {
                throw CameraError.invalid("Recovery requires a record from an interrupted or failed unverified test.")
            }
        }
    }
}
#endif
