import Foundation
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
        let values = tables.floats(at: 16)
        let knots = Array(values.prefix(n))
        guard values.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              knots.first == 0, knots.last == 1, zip(knots, knots.dropFirst()).allSatisfy(<) else {
            throw PreviewError.malformedTables
        }
        bundledDigest = bundled ? info.sha256 : nil
        looks = info.looks
        axis = knots
        grid = stride(from: n, to: values.count, by: 3).map {
            SIMD3(values[$0], values[$0 + 1], values[$0 + 2])
        }
    }

    /// Interpolate at the declared axis locations, including both endpoints.
    @inline(__always)
    private func bracket(_ value: Float) -> (Int, Float) {
        var lower = 0, upper = axis.count - 1
        while upper - lower > 1 {
            let mid = (lower + upper) / 2
            if value < axis[mid] { upper = mid } else { lower = mid }
        }
        return (lower, (value - axis[lower]) / (axis[upper] - axis[lower]))
    }

    /// Trilinear interpolation of encoded sRGB triples. The fastest grid
    /// index is blue, then green, then red. No extra transfer curve is applied.
    public func render(_ image: CameraRGB, using lookID: String) throws -> PreviewImage {
        guard let look = looks.firstIndex(where: { $0.id == lookID }) else {
            throw PreviewError.unknownLook
        }
        let n = axis.count, plane = n * n, start = look * n * plane
        let pixels = image.linearRGB
        var output = [Float](repeating: 0, count: pixels.count)
        for i in stride(from: 0, to: pixels.count, by: 3) {
            if i & 4095 == 0 { try Task.checkCancellation() }
            let (r, red) = bracket(pixels[i])
            let (g, green) = bracket(pixels[i + 1])
            let (b, blue) = bracket(pixels[i + 2])
            let base = start + plane * r + n * g + b
            func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ weight: Float) -> SIMD3<Float> {
                a + weight * (b - a)
            }
            func slice(_ k: Int) -> SIMD3<Float> {
                let low = mix(grid[k], grid[k + 1], blue)
                let high = mix(grid[k + n], grid[k + n + 1], blue)
                return mix(low, high, green)
            }
            let rgb = mix(slice(base), slice(base + plane), red)
            output[i] = rgb.x
            output[i + 1] = rgb.y
            output[i + 2] = rgb.z
        }
        return PreviewImage(width: image.width, height: image.height, sRGB: output)
    }
}
