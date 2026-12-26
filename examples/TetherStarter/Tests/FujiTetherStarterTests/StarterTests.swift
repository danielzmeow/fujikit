import Foundation
import FujiKit
import ImageIO
import Testing
@testable import FujiTetherStarter

@Test("Preview emits distinct decodable images and stops on disconnect")
func preview() async throws {
    var feed = PreviewFeed(interval: .zero, disconnectAfter: 2).makeAsyncIterator()
    let first = try #require(await feed.next())
    let second = try #require(await feed.next())
    #expect(first.number == 1 && second.number == 2)
    #expect(first.jpeg != second.jpeg)
    for frame in [first, second] {
        let source = try #require(CGImageSourceCreateWithData(frame.jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 640 && image.height == 480)
    }
    await #expect(throws: PreviewFeed.Fault.disconnected) { try await feed.next() }
    #expect(try await feed.next() == nil)
}

@Test("A cancelled preview finishes without another frame")
func cancelPreview() async {
    let task = Task {
        var feed = PreviewFeed(interval: .zero).makeAsyncIterator()
        _ = try await feed.next()
        withUnsafeCurrentTask { $0?.cancel() }
        return try await feed.next()
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test("Recovering and declining use the same camera and never shoot twice")
func retryChoice() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let camera = FakeTetherCamera(scenario: .releaseReplyLost)
    await #expect(throws: TetherError.releaseUnconfirmed) {
        try await capture(into: folder, using: camera) { _ in false }
    }
    #expect(await camera.canRecover)
    let pair = try await FujiTether.recover(into: folder, using: camera)
    #expect(pair.saved.count == 2)
    #expect(await camera.framesShot == 1)

    let interrupted = FakeTetherCamera(scenario: .truncatedDownload)
    let recovered = try await capture(into: folder, using: interrupted) { $0 == .invalidFile }
    #expect(recovered.saved.count == 2)
    #expect(await interrupted.framesShot == 1)
}
