import Foundation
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
