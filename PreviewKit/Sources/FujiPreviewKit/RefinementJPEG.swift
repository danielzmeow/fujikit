import Foundation

/// Structural screen for standalone 8-bit JPEGs. This does not decode entropy
/// data or prove camera origin. Keep the adapter's own full decode and checks.
enum RefinementJPEG {
    static func accepts(_ data: Data) -> Bool {
        guard (4...128 * 1024 * 1024).contains(data.count) else { return false }
        return data.withUnsafeBytes { bytes in
            let b = bytes.bindMemory(to: UInt8.self)
            guard b[0] == 0xff, b[1] == 0xd8, b[b.count-2] == 0xff, b[b.count-1] == 0xd9 else {
                return false
            }
            func word(_ i: Int) -> Int { Int(b[i]) * 256 + Int(b[i+1]) }
            var i = 2
            var frame = Set<UInt8>(), scanned = Set<UInt8>()
            var quantization = false, huffman = false
            while i < b.count {
                guard b[i] == 0xff, !Task.isCancelled else { return false }
                while i < b.count && b[i] == 0xff { i += 1 }
                guard i < b.count else { return false }
                let marker = b[i]
                i += 1
                if marker == 0xd9 { return i == b.count && !frame.isEmpty && frame == scanned }
                guard i + 2 <= b.count else { return false }
                let length = word(i), end = i + length
                guard length >= 2, end <= b.count else { return false }
                switch marker {
                case 0xdb: // Quantization tables
                    guard length >= 67 else { return false }
                    quantization = true
                case 0xc4: // Huffman tables
                    guard length >= 20 else { return false }
                    huffman = true
                case 0xc0...0xc2: // Baseline, extended sequential or progressive
                    guard frame.isEmpty, length >= 11, b[i+2] == 8,
                          word(i+3) > 0, word(i+5) > 0 else { return false }
                    let channels = Int(b[i+7])
                    guard [1, 3].contains(channels), length == 8 + 3 * channels else { return false }
                    for c in 0..<channels { frame.insert(b[i+8+3*c]) }
                    guard frame.count == channels else { return false }
                case 0xda:
                    guard quantization, huffman, length >= 8 else { return false }
                    let channels = Int(b[i+2])
                    guard channels <= frame.count, length == 6 + 2 * channels else { return false }
                    let ids = Set((0..<channels).map { b[i+3+2*$0] })
                    guard ids.count == channels, ids.isSubset(of: frame) else { return false }
                    scanned.formUnion(ids)
                    i = end
                    var hasData = false
                    while i + 1 < b.count {
                        if i & 65535 == 0 && Task.isCancelled { return false }
                        if b[i] != 0xff {
                            hasData = true
                            i += 1
                        } else if b[i+1] == 0x00 { // Escaped FF byte
                            hasData = true
                            i += 2
                        } else if (0xd0...0xd7).contains(b[i+1]) {
                            guard hasData else { return false }
                            hasData = false
                            i += 2
                        } else {
                            break
                        }
                    }
                    guard hasData else { return false }
                    continue
                case 0xe0...0xef, 0xfe, 0xdd: break // Application, comment, restart interval
                default: return false
                }
                i = end
            }
            return false
        }
    }
}
