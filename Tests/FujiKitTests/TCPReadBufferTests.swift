import Foundation
import Testing
@testable import FujiKit

struct TCPReadBufferTests {
    @Test func fragmentedPacketsAndReconnect() {
        let block = 64 * 1024
        let stream = Data((0..<(4 * block + 1)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 11)) })
        var input = TCPLink.ReadBuffer()
        for _ in 0..<3 {
            var output = Data(capacity: stream.count)
            var sent = 0
            for size in [1, 3, 137, block, 2 * block, block - 140] {
                input.append(stream[sent..<(sent + size)])
                sent += size
            }
            #expect(input.available == stream.count)
            for _ in 0..<1024 { input.read(count: 4, into: &output) }
            input.read(count: 2 * block - 4096, into: &output)
            #expect(input.bufferOffset == 2 * block) // one byte short of half
            input.read(count: 1, into: &output)
            #expect(input.bufferOffset == 0)
            input.read(count: block - 1, into: &output)
            #expect(input.bufferOffset == block - 1)
            input.read(count: 1, into: &output)
            #expect(input.bufferOffset == 0)
            #expect(input.available == block)
            input.read(count: block, into: &output)
            #expect(output == stream)
            #expect(input.available == 0)
            #expect(input.bufferOffset == 0)

            input.append(stream)
            input.read(count: 4, into: &output)
            input.reset() // close with unread data before the next connection
            #expect(input.available == 0)
            #expect(input.bufferOffset == 0)
        }
    }
}
