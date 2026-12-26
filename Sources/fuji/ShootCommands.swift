// Rehearsal-only adaptation of kostanye/fujikit d16c8a0, MIT.
#if os(macOS)
import Foundation
import FujiKit

@MainActor
enum ShootCLI {
    static let commands: Set<String> = ["shoot"]
    static let usage = """
        fuji shoot --rehearse [--lost-reply] [--dest DIR] [--json]
            Simulate one tethered frame. Physical shutter control is disabled.
            --lost-reply simulates a missing shutter reply and retrieves the pair without firing again.
            Save a synthetic RAF and JPEG in a new REHEARSAL subfolder.
            Without --dest the output goes under the system temporary folder.
            --json prints one receipt on success.
        fuji shoot --inspect [--json]
            Read tether capabilities over USB. No shutter release or settings changes.
        """

    private struct Receipt: Encodable {
        struct File: Encodable {
            let path: String
            let bytes: Int
        }
        struct Recovery: Encodable {
            let reason = "releaseUnconfirmed"
            let fullPresses: Int
            let additionalPresses: Int
            let recoveredFiles: Int
        }
        let rehearsal = true
        let frames: Int
        let existingObjects: Int
        let files: [File]
        let recovery: Recovery?
    }

    static func run(_ argv: [String]) async throws {
        if argv == ["shoot", "--help"] || argv == ["shoot", "-h"] { print(usage); return }
        var dest: String?
        var json = false
        var rehearse = false
        var lostReply = false
        var it = argv.makeIterator()
        guard it.next() == "shoot" else { throw CameraError.invalid(usage) }
        while let option = it.next() {
            switch option {
            case "--rehearse" where !rehearse: rehearse = true
            case "--lost-reply" where !lostReply: lostReply = true
            case "--json" where !json: json = true
            case "--dest" where dest == nil:
                guard let path = it.next(), !path.isEmpty, !path.hasPrefix("-") else {
                    throw CameraError.invalid("--dest requires a directory.\n\(usage)")
                }
                dest = path
            default: throw CameraError.invalid("Unsupported or repeated option.\n\(usage)")
            }
        }
        guard rehearse else { throw CameraError.invalid("Physical capture is disabled.\n\(usage)") }
        let folder = dest.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let camera = FakeTetherCamera(scenario: lostReply ? .releaseReplyLost : .success)
        let frame: FujiTether.Frame
        let recovery: Receipt.Recovery?
        do {
            let original = try await FujiTether.rehearse(into: folder, using: camera)
            guard !lostReply else { throw CameraError.invalid("Expected a lost simulated shutter reply.") }
            frame = original
            recovery = nil
        } catch TetherError.releaseUnconfirmed where lostReply {
            // Keep the same camera and baseline. Only a file check is safe here.
            let before = await camera.releases.count
            frame = try await FujiTether.recover(into: folder, using: camera)
            let releases = await camera.releases
            let fullPresses = releases.filter { $0 == LiveRelease.fullPressReleaseHalf }.count
            guard fullPresses == 1, releases.count == before, await camera.framesShot == 1 else {
                throw CameraError.invalid("Could not verify a single simulated shutter release.")
            }
            recovery = .init(fullPresses: fullPresses, additionalPresses: releases.count - before,
                             recoveredFiles: frame.saved.count)
        }
        let receipt = Receipt(
            frames: await camera.framesShot, existingObjects: frame.alreadyThere,
            files: frame.saved.map { .init(path: $0.url.path, bytes: $0.bytes) },
            recovery: recovery
        )
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(receipt), as: UTF8.self))
        } else {
            print("REHEARSAL only. One simulated frame. No physical camera contacted.")
            if receipt.recovery != nil {
                print("Simulated shutter reply lost. Recovered the pair without pressing the shutter again.")
            }
            for file in receipt.files { print("Verified \(file.bytes) bytes at \(file.path)") }
            print("The RAF is a synthetic test header. The JPEG contains synthetic pixels.")
        }
    }
}
#endif
