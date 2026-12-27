import Dispatch
import Foundation
import Synchronization
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct PreviewLook: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
}

/// Load once and reuse across frames and looks. Rendering is CPU-only.
/// The bundled color measurements are for X100VI 1.32, ISO 125, DR100 and
/// unshifted Auto WB. This does not reconstruct a recipe or a camera JPEG.
public struct PreviewCatalog: Sendable {
    public let looks: [PreviewLook]
    let bundledDigest: String?
    private let axis: [Float]
    private let invSpan: [Float]
    private let axisIndex: [UInt8]
    private let grid: [SIMD3<Float>]

    private struct Manifest: Decodable {
        let format, model, input, output: String
        let grid: Int?
        let sha256: String?
        let looks: [PreviewLook]
    }

    public static func bundled() throws -> Self {
        guard let manifestURL = Bundle.module.url(forResource: "tables", withExtension: "json"),
              let tableURL = Bundle.module.url(forResource: "tables", withExtension: "bin"),
              let manifest = try? Data(contentsOf: manifestURL),
              let tables = try? Data(contentsOf: tableURL) else {
            throw PreviewError.tablesUnavailable
        }
        return try Self(manifest: manifest, tables: tables, bundled: true)
    }

    init(manifest: Data, tables: Data, bundled: Bool = false) throws {
        guard tables.count >= 16, tables.starts(with: "FKLUT001".utf8),
              let info = try? JSONDecoder().decode(Manifest.self, from: manifest),
              info.format == "FKLUT001", info.model == "X100VI",
              info.input == "linear-camera-rgb-v1", info.output == "srgb-v1" else {
            throw PreviewError.malformedTables
        }
        let n = tables.integer(at: 8), count = tables.integer(at: 12)
        guard (2...65).contains(n), (1...64).contains(count), info.looks.count == count,
              info.looks.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }),
              Set(info.looks.map(\.id)).count == count,
              tables.count == 16 + 4 * (n + 3 * count * n * n * n) else {
            throw PreviewError.malformedTables
        }
        if bundled {
            guard n == 33, info.grid == n, count == 20, info.sha256?.count == 64 else {
                throw PreviewError.malformedTables
            }
            #if canImport(CryptoKit)
            let pin = SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined()
            guard pin == "825142a3bc42e33cd096f528e406bd188f2ba0a03e5ca0375b4f2872bb9fa80d" else {
                throw PreviewError.malformedTables
            }
            let digest = SHA256.hash(data: tables).map { String(format: "%02x", $0) }.joined()
            guard digest == info.sha256 else { throw PreviewError.malformedTables }
            #endif
        }
        let values = try tables.normalizedFloats(at: 16, invalid: .malformedTables)
        let knots = Array(values.prefix(n))
        guard knots.first == 0, knots.last == 1, zip(knots, knots.dropFirst()).allSatisfy(<) else {
            throw PreviewError.malformedTables
        }
        bundledDigest = bundled ? info.sha256 : nil
        looks = info.looks
        axis = knots
        invSpan = (0..<(n - 1)).map { 1 / (knots[$0 + 1] - knots[$0]) }
        var lower = 0
        axisIndex = (0..<4096).map { bucket in
            let value = Float(bucket) / 4095
            while lower < n - 2 && knots[lower + 1] <= value { lower += 1 }
            return UInt8(lower)
        }
        grid = values.withUnsafeBufferPointer { source in
            let count = (source.count - n) / 3
            return [SIMD3<Float>](unsafeUninitializedCapacity: count) { nodes, initialized in
                for i in 0..<count {
                    let k = n + i * 3
                    nodes[i] = SIMD3(source[k], source[k + 1], source[k + 2])
                }
                initialized = count
            }
        }
    }

    /// Trilinear interpolation of encoded sRGB triples. The fastest grid
    /// index is blue, then green, then red. No extra transfer curve is applied.
    public func render(_ image: CameraRGB, using lookID: String) throws -> PreviewImage {
        guard let look = looks.firstIndex(where: { $0.id == lookID }) else {
            throw PreviewError.unknownLook
        }
        try Task.checkCancellation()
        let n = axis.count, start = look * n * n * n
        let pixels = image.linearRGB
        let output = try [Float](unsafeUninitializedCapacity: pixels.count) { buffer, initialized in
            // Each tile owns disjoint triples. All workers join before the buffer
            // escapes. On cancellation discard the storage (Float is trivial).
            nonisolated(unsafe) let destination = buffer.baseAddress!
            try forEachRGBTile(sampleCount: pixels.count) { range in
                pixels.withUnsafeBufferPointer { input in
                    grid.withUnsafeBufferPointer { nodes in
                        Self.renderTile(range, input: input.baseAddress!, output: destination,
                                        grid: nodes.baseAddress! + start, n: n, axis: axis,
                                        indices: axisIndex, invSpan: invSpan)
                    }
                }
            }
            initialized = pixels.count
        }
        return PreviewImage(width: image.width, height: image.height, sRGB: output)
    }

    private static func renderTile(_ range: Range<Int>, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>,
                                   grid: UnsafePointer<SIMD3<Float>>, n: Int, axis: UnsafePointer<Float>,
                                   indices: UnsafePointer<UInt8>, invSpan: UnsafePointer<Float>) {
        let plane = n * n, lastKnot = n - 1
        @inline(__always)
        func bracket(_ value: Float) -> (Int, Float) {
            // CameraRGB validates 0...1. Correct both for bucket rounding and
            // custom grids with several knots inside a single bucket.
            var lo = Int(indices[Int(value * 4095)])
            while lo + 1 < lastKnot && value >= axis[lo + 1] { lo &+= 1 }
            while lo > 0 && value < axis[lo] { lo &-= 1 }
            if value == 1 { return (lo, 1) }
            let delta = value - axis[lo], scale = invSpan[lo]
            // The reciprocal of a valid subnormal gap can overflow.
            return (lo, scale.isFinite ? delta * scale : delta / (axis[lo + 1] - axis[lo]))
        }
        @inline(__always)
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ weight: Float) -> SIMD3<Float> {
            a + weight * (b - a)
        }
        var i = range.lowerBound
        while i < range.upperBound {
            let (r, red) = bracket(input[i])
            let (g, green) = bracket(input[i + 1])
            let (b, blue) = bracket(input[i + 2])
            let base = plane * r + n * g + b
            func slice(_ k: Int) -> SIMD3<Float> {
                let low = mix(grid[k], grid[k + 1], blue)
                let high = mix(grid[k + n], grid[k + n + 1], blue)
                return mix(low, high, green)
            }
            let rgb = mix(slice(base), slice(base + plane), red)
            output[i] = rgb.x
            output[i + 1] = rgb.y
            output[i + 2] = rgb.z
            i += 3
        }
    }
}

/// Ranges are in interleaved samples and never split a pixel.
package func forEachRGBTile(sampleCount: Int, _ body: @Sendable (Range<Int>) -> Void) throws {
    let size = 16_384 * 3
    if sampleCount < size {
        try Task.checkCancellation()
        body(0..<sampleCount)
    } else {
        try withUnsafeCurrentTask { task in
            // Dispatch workers do not inherit the calling task. Only read its
            // cancellation bit, synchronously within the task handle's lifetime.
            nonisolated(unsafe) let caller = task
            let cancelled = Atomic<Bool>(false)
            DispatchQueue.concurrentPerform(iterations: (sampleCount + size - 1) / size) { tile in
                if cancelled.load(ordering: .relaxed) { return }
                if caller?.isCancelled == true {
                    cancelled.store(true, ordering: .relaxed)
                    return
                }
                let start = tile * size
                body(start..<min(start + size, sampleCount))
            }
            if cancelled.load(ordering: .relaxed) { throw CancellationError() }
        }
    }
    try Task.checkCancellation()
}
