import Foundation
import XCTest
@testable import FujiPreviewKit

final class CorrectionTests: XCTestCase {
    typealias Object = [String: Any]

    // Fabricated in memory. The wire format requires a false synthetic flag.
    private func document(mono: Bool = false) -> Object {
        let levels = (0...8).map { Double($0) / 8 }
        let values = levels.map { r in
            levels.map { g in
                levels.map { b in mono ? [r*g*b] : [b, r*g, 1-g] }
            }
        }
        let profile: Object = ["format": "fujibench.color-profile.v1", "space": "srgb",
                               "method": "lut", "mono": mono, "values": values]
        let decoder: Object = ["stage": "libraw-half-as-shot-linear-srgb-v1", "long_edge": 1200,
                               "rawpy": "0.28.0", "libraw": [0, 22, 2], "opencv": "5.1.0.95"]
        return [
            "format": "fujibench.correction.v1", "synthetic": false, "model": "X100VI", "firmware": "1.10",
            "camera_stage": "libraw-half-x100vi-linear-as-shot-fixed-white-v1",
            "catalog_sha256": "5b7bc6695964a15e77706d49559f2ad77a5fcf5488f3412e519f82bbcb08037f",
            "inventory_id": String(repeating: "b", count: 64), "look": "fixture-look",
            "mono": mono, "simulation": mono ? "acros-r" : "classic-chrome",
            "settings": mono ? ["ColorSpace": "sRGB", "Saturation": "Acros Red Filter"]
                             : ["ColorSpace": "sRGB", "FilmMode": "Classic Chrome"],
            "profile": profile, "decoder": decoder
        ]
    }

    private func parse(_ doc: Object) throws -> FrozenCorrection {
        try FrozenCorrection(json: JSONSerialization.data(withJSONObject: doc))
    }

    private func reject(_ doc: Object, line: UInt = #line) {
        XCTAssertThrowsError(try parse(doc), line: line) {
            XCTAssertEqual($0 as? PreviewError, .invalidCorrection, line: line)
        }
    }

    func testAbsoluteTableAfterSimulationAndExactFirmware() throws {
        let catalog = try PreviewCatalog.bundled()
        let profile = try parse(document())
        let frame = try CameraRGB(model: "X100VI", width: 2, height: 1,
                                  linearRGB: [0.03, 0.44, 0.91, 0.72, 0.085, 0.5])
        let base = try catalog.render(frame, using: "classic-chrome").sRGB
        let result = try catalog.render(frame, correction: profile, firmware: "1.10")
        for i in [0, 3] {
            XCTAssertEqual(result.sRGB[i], base[i+2], accuracy: 1e-6)
            XCTAssertEqual(result.sRGB[i+1], base[i] * base[i+1], accuracy: 1e-6)
            XCTAssertEqual(result.sRGB[i+2], 1 - base[i+1], accuracy: 1e-6)
        }
        XCTAssertEqual(profile.adjusted([1, 1, 1]), [1, 1, 0])
        XCTAssertEqual(profile.adjusted(.zero), [0, 0, 1])
        for mismatch in ["1.1", "1.10 ", "1.32", ""] {
            XCTAssertThrowsError(try catalog.render(frame, correction: profile, firmware: mismatch)) {
                XCTAssertEqual($0 as? PreviewError, .firmwareMismatch)
            }
        }
    }

    func testMonochromeReplicatesSingleChannel() throws {
        let profile = try parse(document(mono: true))
        XCTAssertEqual(profile.simulation, "acros-r")
        for rgb: SIMD3<Float> in [.zero, [1, 1, 1], [0.32, 0.81, 0.995]] {
            let result = profile.adjusted(rgb)
            XCTAssertEqual(result.x, rgb.x * rgb.y * rgb.z, accuracy: 1e-6)
            XCTAssertEqual(result.x, result.y)
            XCTAssertEqual(result.x, result.z)
        }
    }

    func testSepiaAndTintedAcrosKeepThreeChannels() throws {
        for (simulation, name, tint) in [("sepia", "B&W Sepia", 0), ("acros-r", "Acros Red Filter", -1)] {
            var doc = document(mono: true)
            doc["settings"] = ["ColorSpace": "sRGB", "Saturation": name, "BWAdjustment": tint] as Object
            doc["simulation"] = simulation
            reject(doc)
            doc["profile"] = document()["profile"]
            let fit = try parse(doc)
            XCTAssertFalse(fit.mono)
            let output = fit.adjusted([0.5, 0.5, 0.5])
            XCTAssertNotEqual(output.x, output.y)
        }
    }

    func testRejectsWrongStagesVersionsAndSimulationBindings() throws {
        let base = document()
        let changes: Object = [
            "format": "fujibench.color-profile.v1", "model": "X-T5", "synthetic": true, "firmware": "1.10a",
            "camera_stage": "srgb", "inventory_id": "bad", "catalog_sha256": String(repeating: "0", count: 64),
            "look": "../file", "mono": true, "simulation": "astia"
        ]
        for (key, value) in changes {
            var doc = base
            doc[key] = value
            reject(doc)
        }
        for field in ["rawpy", "libraw", "opencv", "stage", "long_edge", "unknown"] {
            var decoder = try XCTUnwrap(base["decoder"] as? Object)
            decoder[field] = "wrong"
            reject(base.merging(["decoder": decoder]) { _, new in new })
        }
        for tags in [["ColorSpace": "AdobeRGB", "FilmMode": "Classic Chrome"],
                     ["ColorSpace": "sRGB", "FilmMode": "Classic Chrome", "Saturation": "Acros"],
                     ["ColorSpace": "sRGB", "FilmMode": "Unknown"]] {
            reject(base.merging(["settings": tags]) { _, new in new })
        }
        let both = ["ColorSpace": "sRGB", "FilmMode": "Classic Chrome", "Saturation": "Acros Red Filter"]
        reject(document(mono: true).merging(["settings": both]) { _, new in new })
    }

    func testRejectsInvalidCoefficientsShapeAndMethod() throws {
        let base = document()
        let valid = try XCTUnwrap(base["profile"] as? Object)
        for (key, value) in ["format": "v2", "mono": true, "space": "linear", "method": "affine",
                             "extra": true, "values": []] as Object {
            let changed = valid.merging([key: value]) { _, new in new }
            reject(base.merging(["profile": changed]) { _, new in new })
        }
        for point: [Any] in [[0], [0, 1], [0, 0, 0, 0], [0, true, 0], [0, "1", 0], [0, -0.1, 0], [0, 1.1, 0]] {
            var values = try XCTUnwrap(valid["values"] as? [[[[Any]]]])
            values[8][8][8] = point
            let changed = valid.merging(["values": values]) { _, new in new }
            reject(base.merging(["profile": changed]) { _, new in new })
        }
        XCTAssertThrowsError(try FrozenCorrection(json: Data("{}".utf8)))
    }
}

extension CorrectionTests {
    @MainActor
    func testCancelledRenderAndCorrectionThrowBeforeProcessing() async throws {
        let catalog = try PreviewCatalog.bundled()
        let profile = try parse(document())
        let frame = try CameraRGB(model: "X100VI", width: 256, height: 256,
                                  linearRGB: Array(repeating: 0.25, count: 3 * 256 * 256))
        let work = Task { @MainActor in
            var rgb = frame.linearRGB
            XCTAssertThrowsError(try catalog.render(frame, using: profile.simulation)) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertThrowsError(try profile.apply(to: &rgb)) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertTrue(rgb.elementsEqual(frame.linearRGB))
        }
        work.cancel()
        try await work.value
    }

    func testMultiTileCorrectionMatchesSerialDoubleInterpolation() throws {
        let profile = try parse(document())
        let catalog = try PreviewCatalog.bundled()
        let side = 257
        let pixels = (0..<(3 * side * side)).map { Float(($0 * 7919) % 65537) / 65536 }
        let frame = try CameraRGB(model: "X100VI", width: side, height: side, linearRGB: pixels)
        let base = try catalog.render(frame, using: profile.simulation).sRGB
        let output = try catalog.render(frame, correction: profile, firmware: "1.10").sRGB
        XCTAssertEqual(output.count, base.count)
        for i in stride(from: 0, to: base.count, by: 3) {
            let expected = profile.adjusted([base[i], base[i + 1], base[i + 2]])
            let actual = SIMD3(output[i], output[i + 1], output[i + 2])
            guard actual == expected else { return XCTFail("Correction differs at pixel \(i / 3)") }
            // Independent closed form for this trilinear fixture.
            let analytic = SIMD3(base[i + 2], base[i] * base[i + 1], 1 - base[i + 1])
            let error = actual - analytic
            guard max(abs(error.x), abs(error.y), abs(error.z)) < 1e-6 else {
                return XCTFail("Incorrect interpolation at pixel \(i / 3)")
            }
        }
    }
}
