import Foundation
import Synchronization
import XCTest
@testable import FujiPreviewKit

final class PreviewTests: XCTestCase {
    private let manifest = """
    {"format":"FKLUT001","model":"X100VI","input":"linear-camera-rgb-v1","output":"srgb-v1",
    "looks":[{"id":"cross","name":"Cross terms"},{"id":"square","name":"Nonlinear"}]}
    """

    private func bytes(_ magic: String, _ a: UInt32, _ b: UInt32, _ values: [Float]) -> Data {
        var data = Data(magic.utf8)
        for word in [a, b] + values.map(\.bitPattern) {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    private func tables() -> Data {
        let levels: [Float] = [0, 0.25, 1]
        var nodes = levels
        for look in 0..<2 {
            for r in levels {
                for g in levels {
                    for b in levels {
                        let value = look == 0 ? [r * g * b, g * (1 - r), 1 - b] : [r*r, g*g, b*b]
                        nodes.append(contentsOf: value)
                    }
                }
            }
        }
        return bytes("FKLUT001", 3, 2, nodes)
    }

    private func rejects<T>(_ error: PreviewError, _ body: @autoclosure () throws -> T,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual($0 as? PreviewError, error, file: file, line: line)
        }
    }

    func testCrossTermsAndNonuniformAxis() throws {
        let catalog = try PreviewCatalog(manifest: Data(manifest.utf8), tables: tables())
        let rgb: [Float] = [0.125, 0.5, 0.875, 0, 1, 0.25, 1, 1, 1, 0, 0, 0]
        let input = try CameraRGB(model: "X100VI", width: 2, height: 2, linearRGB: rgb)
        let result = try catalog.render(input, using: "cross")
        XCTAssertEqual(result.width, 2)
        XCTAssertEqual(result.height, 2)
        XCTAssertEqual(result.sRGB.count, 12)
        for i in stride(from: 0, to: rgb.count, by: 3) {
            let r = rgb[i], g = rgb[i+1], b = rgb[i+2]
            XCTAssertEqual(result.sRGB[i], r * g * b, accuracy: 1e-6)
            XCTAssertEqual(result.sRGB[i+1], g * (1 - r), accuracy: 1e-6)
            XCTAssertEqual(result.sRGB[i+2], 1 - b, accuracy: 1e-6)
        }
        let square = try catalog.render(input, using: "square")
        // Linear interpolation of squared knots differs from squaring the input.
        XCTAssertEqual(square.sRGB[0], 0.03125, accuracy: 1e-6)
        XCTAssertEqual(square.sRGB[1], 0.375, accuracy: 1e-6)
        XCTAssertEqual(square.sRGB[2], 0.84375, accuracy: 1e-6)
        XCTAssertEqual(Array(square.sRGB[3...]), [0, 1, 0.0625, 1, 1, 1, 0, 0, 0])
        rejects(.unknownLook, try catalog.render(input, using: "other"))
    }

    func testInterchangeUnalignedSliceAndOutputRejection() throws {
        let payload = bytes("FKCAM001", 1, 1, [0.25, 1, 0])
        let data = (Data([255]) + payload).dropFirst()
        let input = try CameraRGB(interchange: data)
        XCTAssertEqual(input.linearRGB, [0.25, 1, 0])
        let catalog = try PreviewCatalog(manifest: Data(manifest.utf8), tables: tables())
        let encoded = try catalog.render(input, using: "cross").interchange()
        XCTAssertEqual(encoded, bytes("FKSRG001", 1, 1, [0, 0.75, 1]))
        rejects(.incompatibleInput, try CameraRGB(interchange: encoded))
        rejects(.incompatibleInput, try CameraRGB(interchange: Data([0xff, 0xd8, 0xff])))
        rejects(.incompatibleInput, try CameraRGB(interchange: bytes("FKCAM002", 1, 1, [0, 0, 0])))
        rejects(.invalidDimensions, try CameraRGB(interchange: payload.dropLast()))
        rejects(.invalidDimensions, try CameraRGB(interchange: payload + Data([0, 0, 0, 0])))
        rejects(.invalidDimensions, try CameraRGB(interchange: bytes("FKCAM001", .max, .max, [])))
    }

    func testRejectsInvalidModelSizesAndSamples() {
        rejects(.incompatibleInput,
                try CameraRGB(model: "X-T5", width: 1, height: 1, linearRGB: [0, 0, 0]))
        for width in [-1, 0, 2, Int.max] {
            rejects(.invalidDimensions,
                    try CameraRGB(model: "X100VI", width: width, height: 1, linearRGB: [0, 0, 0]))
        }
        for bad: Float in [-0.01, 1.01, .nan, .infinity, -.infinity] {
            rejects(.invalidSamples, try CameraRGB(interchange: bytes("FKCAM001", 1, 1, [0, bad, 1])))
        }
    }

    func testRejectsInvalidGridsAndMetadata() {
        let good = tables()
        let info = Data(manifest.utf8)
        for bad in [Data(), good.dropLast(), good + Data([1]), bytes("FKLUT001", .max, .max, [])] {
            rejects(.malformedTables, try PreviewCatalog(manifest: info, tables: bad))
        }
        for (offset, value): (Int, Float) in [(16, 0.1), (20, 0), (24, 0.9), (28, .nan), (32, 2)] {
            var damaged = good
            damaged.replaceSubrange(offset..<offset+4, with: bytes("", 0, 0, [value]).suffix(4))
            rejects(.malformedTables, try PreviewCatalog(manifest: info, tables: damaged))
        }
        for (old, new) in [("X100VI", "X-T5"), ("linear-camera-rgb-v1", "srgb-v1"),
                           ("square", "cross"), ("FKLUT001", "FKLUT002")] {
            let bad = manifest.replacingOccurrences(of: old, with: new)
            rejects(.malformedTables, try PreviewCatalog(manifest: Data(bad.utf8), tables: good))
        }
    }

    func testBundledLooksAndAsymmetricMeasuredKnot() throws {
        let catalog = try PreviewCatalog.bundled()
        XCTAssertEqual(catalog.looks.count, 20)
        XCTAssertEqual(Set(catalog.looks.map(\.id)).count, 20)
        // Directly read from the bundled grid at [7,13,25]. Distinct indices
        // catch RGB axis transposition and misordered or offset look blocks.
        let input = try CameraRGB(model: "X100VI", width: 1, height: 1,
                                  linearRGB: [0.035309024, 0.13783053, 0.58094907])
        let examples: [String: [Float]] = [
            "provia": [0.00219056, 0.5137868, 0.99955577],
            "classic-chrome": [0.00248162, 0.5070466, 0.9213082],
            "reala-ace": [0.0036152, 0.44264707, 0.84313726],
        ]
        for look in catalog.looks {
            let values = try catalog.render(input, using: look.id).sRGB
            XCTAssertTrue(values.allSatisfy { (0...1).contains($0) })
        }
        for (id, expected) in examples {
            let values = try catalog.render(input, using: id).sRGB
            for (a, b) in zip(values, expected) {
                XCTAssertEqual(a, b, accuracy: 1e-6, id)
            }
        }
    }
}

extension PreviewTests {
    private func randomSamples(pixels: Int) -> [Float] {
        var state: UInt32 = 0x58_100_01
        return (0..<(pixels * 3)).map { _ in
            state = 1664525 &* state &+ 1013904223
            return Float(state >> 8) / 16_777_216
        }
    }

    func testBundledRenderAgainstScalarBinarySearch() throws {
        let catalog = try PreviewCatalog.bundled()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "tables", withExtension: "bin"))
        let data = try Data(contentsOf: url)
        let n = 33
        // Read just the first look directly from the file, independent of grid packing.
        let values = data.withUnsafeBytes { bytes in
            (0..<(n + 3 * n * n * n)).map { i in
                let word = bytes.loadUnaligned(fromByteOffset: 16 + i * 4, as: UInt32.self)
                return Float(bitPattern: UInt32(littleEndian: word))
            }
        }
        let axis = Array(values.prefix(n))
        func bracket(_ v: Float) -> (Int, Float) {
            var lo = 0, hi = n - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if v < axis[mid] { hi = mid } else { lo = mid }
            }
            return (lo, (v - axis[lo]) / (axis[hi] - axis[lo]))
        }
        func mix(_ a: Float, _ b: Float, _ weight: Float) -> Float {
            a + weight * (b - a)
        }
        var rgb = [Float]()
        for r: Float in [0, 1] {
            for g: Float in [0, 1] {
                for b: Float in [0, 1] { rgb += [r, g, b] }
            }
        }
        for i in axis.indices { rgb += [axis[i], axis[n - 1 - i], axis[(i + 7) % n]] }
        let exactCount = rgb.count
        rgb += [.leastNonzeroMagnitude, 0.00001, 0.00012, 0.000244, 0.000488, 0.000499]
        for v in axis.dropFirst().dropLast() { rgb += [v.nextDown, v, v.nextUp] }
        rgb += randomSamples(pixels: 10_000)
        let image = try CameraRGB(model: "X100VI", width: rgb.count / 3, height: 1, linearRGB: rgb)
        let result = try catalog.render(image, using: catalog.looks[0].id).sRGB
        var maxError: Float = 0
        for i in stride(from: 0, to: rgb.count, by: 3) {
            let (r, u) = bracket(rgb[i]), (g, v) = bracket(rgb[i + 1]), (b, w) = bracket(rgb[i + 2])
            for channel in 0..<3 {
                func row(_ x: Int, _ y: Int) -> Float {
                    let j = n + 3 * ((x * n + y) * n + b) + channel
                    return mix(values[j], values[j + 3], w)
                }
                let low = mix(row(r, g), row(r, g + 1), v)
                let high = mix(row(r + 1, g), row(r + 1, g + 1), v)
                let expected = mix(low, high, u)
                let actual = result[i + channel]
                if i < exactCount { XCTAssertEqual(actual, expected) }
                guard actual.isFinite else { return XCTFail("Nonfinite sample at \(i + channel)") }
                maxError = max(maxError, abs(actual - expected))
            }
        }
        XCTAssertLessThan(maxError, 1e-6)
    }

    func testKnotsSharingOneBucketAndSubnormalSpan() throws {
        let axis: [Float] = [0, 2 * Float.leastNonzeroMagnitude, 0.00001, 0.00002, 0.00003, 1]
        let n = axis.count
        var values = axis
        for _ in 0..<2 {
            for r in axis.indices {
                for g in axis.indices {
                    for b in axis.indices { values += [Float(r) / 8, Float(g) / 8, Float(b) / 8] }
                }
            }
        }
        let table = bytes("FKLUT001", UInt32(n), 2, values)
        let catalog = try PreviewCatalog(manifest: Data(manifest.utf8), tables: table)
        let input = try CameraRGB(model: "X100VI", width: 2, height: 1,
                                  linearRGB: [0, .leastNonzeroMagnitude, axis[1], axis[3], axis[4], 1])
        XCTAssertEqual(try catalog.render(input, using: "square").sRGB, [0, 0.0625, 0.125, 0.375, 0.5, 0.625])
    }

    @MainActor
    func testCancellationDuringDispatchSkipsRemainingTiles() async {
        let state = Mutex((task: Optional<Task<Void, any Error>>.none, visited: 0))
        let tiles = 1024
        // The main actor lets us install the handle before the first tile starts.
        let work = Task { @MainActor in
            try forEachRGBTile(sampleCount: tiles * 16_384 * 3) { _ in
                let task = state.withLock {
                    $0.visited += 1
                    return $0.task
                }
                task?.cancel()
            }
        }
        state.withLock { $0.task = work }
        do {
            try await work.value
            XCTFail("Cancelled tile loop returned successfully")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let visited = state.withLock { $0.visited }
        XCTAssertGreaterThan(visited, 0)
        XCTAssertLessThan(visited, tiles)
    }

    func testMultiTileRenderMatchesSerialRowsAndInterchange() throws {
        let catalog = try PreviewCatalog.bundled()
        let side = 257 // four full tiles and a partial tile, with boundaries inside rows
        let rgb = randomSamples(pixels: side * side)
        let payload = bytes("FKCAM001", UInt32(side), UInt32(side), rgb)
        let image = try CameraRGB(interchange: (Data([42]) + payload).dropFirst())
        XCTAssertTrue(image.linearRGB.elementsEqual(rgb))
        let result = try catalog.render(image, using: "classic-chrome")
        for y in 0..<side {
            let range = (y * side * 3)..<((y + 1) * side * 3)
            let row = try CameraRGB(model: "X100VI", width: side, height: 1, linearRGB: Array(rgb[range]))
            let expected = try catalog.render(row, using: "classic-chrome").sRGB
            XCTAssertTrue(result.sRGB[range].elementsEqual(expected), "Row \(y)")
        }
        XCTAssertTrue(result.interchange() == bytes("FKSRG001", UInt32(side), UInt32(side), result.sRGB))
    }
}
