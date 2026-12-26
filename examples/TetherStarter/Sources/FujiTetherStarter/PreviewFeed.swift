import CoreGraphics
import Foundation
import ImageIO

/// Local test pattern for a preview UI. Each request produces at most one JPEG.
/// No independent producer to keep running after the consumer leaves the view.
struct PreviewFeed: AsyncSequence, Sendable {
    enum Fault: Error { case disconnected, encodingFailed }

    struct Frame: Sendable {
        let number: Int
        let jpeg: Data
    }

    var frameCount = 6
    var interval: Duration = .milliseconds(100)
    var disconnectAfter: Int?

    func makeAsyncIterator() -> Iterator { Iterator(feed: self) }

    struct Iterator: AsyncIteratorProtocol {
        let feed: PreviewFeed
        var delivered = 0
        var finished = false

        mutating func next() async throws -> Frame? {
            guard !finished, delivered < feed.frameCount else { return nil }
            finished = true  // Terminal after any error, including cancellation.
            try Task.checkCancellation()
            if delivered == feed.disconnectAfter { throw Fault.disconnected }
            if delivered > 0 { try await Task.sleep(for: feed.interval) }
            let jpeg = try PreviewFeed.pattern(at: delivered)
            try Task.checkCancellation()
            delivered += 1
            finished = false
            return Frame(number: delivered, jpeg: jpeg)
        }
    }

    private static func pattern(at index: Int) throws -> Data {
        let data = NSMutableData()
        guard let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8,
                                      bytesPerRow: 640, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let output = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
        else { throw Fault.encodingFailed }
        for bar in 0..<8 {
            context.setFillColor(gray: CGFloat(bar) / 7, alpha: 1)
            context.fill(CGRect(x: bar * 80, y: 0, width: 80, height: 480))
        }
        context.setFillColor(gray: 0.15, alpha: 1)
        context.fill(CGRect(x: 0, y: 210, width: 640, height: 60))
        context.setFillColor(gray: 1, alpha: 1)
        context.fillEllipse(in: CGRect(x: 16 + 80 * (index % 8), y: 216, width: 48, height: 48))
        guard let image = context.makeImage() else { throw Fault.encodingFailed }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw Fault.encodingFailed }
        return data as Data
    }
}
