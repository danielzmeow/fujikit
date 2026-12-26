import Foundation
import FujiKit

/// Keep the exact fake that saw the release. The retry action cannot take a new frame.
func capture(
    into folder: URL,
    using camera: FakeTetherCamera,
    offerRecovery: @Sendable (TetherError) async -> Bool
) async throws -> FujiTether.Frame {
    do {
        return try await FujiTether.rehearse(into: folder, using: camera)
    } catch let error as TetherError {
        guard error == .releaseUnconfirmed || error == .invalidFile,
              await camera.canRecover, await offerRecovery(error) else { throw error }
        return try await FujiTether.recover(into: folder, using: camera)
    }
}

@main
struct Demo {
    static func main() async throws {
        print("Offline rehearsal. No camera or network connection.")
        do {
            for try await frame in PreviewFeed(disconnectAfter: 2) {
                print("Synthetic preview \(frame.number) · \(frame.jpeg.count) JPEG bytes")
            }
        } catch PreviewFeed.Fault.disconnected {
            print("Preview disconnected. Clear the preview and wait for a new session.")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        for fault in [FakeTetherCamera.Scenario.releaseReplyLost, .truncatedDownload, .releaseBusy] {
            let camera = FakeTetherCamera(scenario: fault)
            print("New rehearsal · \(fault.rawValue)")
            do {
                let frame = try await capture(into: folder, using: camera) { error in
                    print(error.localizedDescription)
                    print("Checking for files once without another press.")
                    return true  // In an app, return the user's choice.
                }
                for file in frame.saved { print(file.url.lastPathComponent, file.bytes, "bytes") }
            } catch TetherError.incompletePair where fault == .releaseBusy {
                print("No complete pair found. Nothing published.")
            }
            print("Simulated frames taken", await camera.framesShot)
        }
    }
}
