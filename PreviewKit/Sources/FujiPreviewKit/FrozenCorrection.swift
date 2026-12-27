import Foundation

/// An explicit recipe fit from fujibench evaluate-looks --fit. The 9³ grid
/// contains absolute sRGB outputs after the measured simulation, not offsets.
public struct FrozenCorrection: Sendable {
    public let firmware: String
    public let simulation: String
    public let look: String
    public let mono: Bool
    private let grid: [SIMD3<Double>]

    fileprivate static let digest = "5b7bc6695964a15e77706d49559f2ad77a5fcf5488f3412e519f82bbcb08037f"

    // Keep the two ExifTool tag namespaces separate, as in evaluate_looks._identify.
    private static let color = [
        "F0/Standard (Provia)": "provia", "F1b/Studio Portrait Smooth Skin Tone (Astia)": "astia",
        "F2/Fujichrome (Velvia)": "velvia", "F4/Velvia": "velvia",
        "Pro Neg. Std": "pro-neg-std", "Pro Neg. Hi": "pro-neg-hi",
        "Classic Chrome": "classic-chrome", "Eterna": "eterna", "Classic Negative": "classic-neg",
        "Bleach Bypass": "eterna-bleach-bypass", "Nostalgic Neg": "nostalgic-neg", "Reala ACE": "reala-ace"
    ]
    private static let gray = [
        "None (B&W)": "monochrome", "B&W Red Filter": "monochrome-r",
        "B&W Yellow Filter": "monochrome-ye", "B&W Green Filter": "monochrome-g",
        "B&W Sepia": "sepia", "Acros": "acros", "Acros Red Filter": "acros-r",
        "Acros Yellow Filter": "acros-ye", "Acros Green Filter": "acros-g"
    ]

    private struct Document: Decodable {
        struct Pipeline: Decodable {
            let stage, rawpy, opencv: String
            let long_edge: Int
            let libraw: [Int]
        }
        struct Settings: Decodable {
            let ColorSpace: String
            let FilmMode, Saturation: String?
        }
        struct Profile: Decodable {
            let format, method, space: String
            let mono: Bool
            let values: [[[[Double]]]]
        }
        let format, model, firmware, simulation, look: String
        let camera_stage, catalog_sha256, inventory_id: String
        let synthetic, mono: Bool
        let decoder: Pipeline
        let settings: Settings
        let profile: Profile
    }

    /// Accept only the pinned camera stage, decoder versions and catalog.
    /// Never load a general sRGB profile or infer a simulation from a filename.
    public init(json: Data) throws {
        guard json.count <= 1_048_576,
              let doc = try? JSONDecoder().decode(Document.self, from: json),
              let fields = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let profile = fields["profile"] as? [String: Any],
              Set(profile.keys) == ["format", "method", "space", "mono", "values"],
              let decoder = fields["decoder"] as? [String: Any],
              Set(decoder.keys) == ["stage", "long_edge", "rawpy", "opencv", "libraw"],
              doc.format == "fujibench.correction.v1", !doc.synthetic, doc.model == "X100VI",
              doc.camera_stage == "libraw-half-x100vi-linear-as-shot-fixed-white-v1",
              doc.catalog_sha256 == Self.digest, doc.settings.ColorSpace == "sRGB",
              doc.decoder.stage == "libraw-half-as-shot-linear-srgb-v1", doc.decoder.long_edge == 1200,
              doc.decoder.rawpy == "0.28.0", doc.decoder.libraw == [0, 22, 2],
              doc.decoder.opencv == "5.1.0.95",
              doc.firmware.wholeMatch(of: /[0-9]+\.[0-9]+/) != nil,
              doc.inventory_id.wholeMatch(of: /[0-9a-f]{64}/) != nil,
              doc.look.wholeMatch(of: /[a-z0-9-]{1,100}/) != nil,
              doc.profile.format == "fujibench.color-profile.v1", doc.profile.method == "lut",
              doc.profile.space == "srgb", let tags = fields["settings"] as? [String: Any]
        else { throw PreviewError.invalidCorrection }
        let film = doc.settings.FilmMode ?? "", saturation = doc.settings.Saturation ?? ""
        let monoID = Self.gray[saturation]
        guard doc.mono ? (film.isEmpty && monoID == doc.simulation)
                       : (monoID == nil && Self.color[film] == doc.simulation)
        else { throw PreviewError.invalidCorrection }

        // A monochrome film ID may still describe a colored output.
        let neutral = doc.mono && doc.simulation != "sepia" &&
            ["BWAdjustment", "BWMagentaGreen"].allSatisfy {
                tags[$0] == nil || (tags[$0] as? NSNumber)?.doubleValue == 0
            }
        guard doc.profile.mono == neutral else { throw PreviewError.invalidCorrection }
        let values = doc.profile.values
        guard values.count == 9 else { throw PreviewError.invalidCorrection }
        var nodes = [SIMD3<Double>]()
        nodes.reserveCapacity(729)
        for plane in values {
            guard plane.count == 9 else { throw PreviewError.invalidCorrection }
            for row in plane {
                guard row.count == 9 else { throw PreviewError.invalidCorrection }
                for node in row {
                    guard node.count == (neutral ? 1 : 3),
                          node.allSatisfy({ $0.isFinite && (0...1).contains($0) })
                    else { throw PreviewError.invalidCorrection }
                    nodes.append(neutral ? SIMD3(repeating: node[0]) : SIMD3(node))
                }
            }
        }
        firmware = doc.firmware
        simulation = doc.simulation
        look = doc.look
        mono = neutral
        grid = nodes
    }

    // Match scipy.ndimage.map_coordinates(order=1) on the encoded output,
    // retaining double precision until conversion back to Float32.
    func adjusted(_ pixel: SIMD3<Float>) -> SIMD3<Float> {
        grid.withUnsafeBufferPointer { Self.adjusted(pixel, grid: $0.baseAddress!) }
    }

    @inline(__always)
    private static func adjusted(_ pixel: SIMD3<Float>, grid: UnsafePointer<SIMD3<Double>>) -> SIMD3<Float> {
        let p = SIMD3<Double>(pixel) * 8
        let r = min(Int(p.x), 7), g = min(Int(p.y), 7), b = min(Int(p.z), 7)
        let base = 81 * r + 9 * g + b
        let u = p.x - Double(r), v = p.y - Double(g), w = p.z - Double(b)
        func slice(_ i: Int) -> SIMD3<Double> {
            let lo = (1 - w) * grid[i] + w * grid[i + 1]
            let hi = (1 - w) * grid[i + 9] + w * grid[i + 10]
            return (1 - v) * lo + v * hi
        }
        return SIMD3<Float>((1 - u) * slice(base) + u * slice(base + 81))
    }

    func apply(to rgb: inout [Float]) throws {
        try Task.checkCancellation()
        try rgb.withUnsafeMutableBufferPointer { buffer in
            // Each tile reads and overwrites only its own complete RGB triples.
            nonisolated(unsafe) let pixels = buffer.baseAddress!
            try forEachRGBTile(sampleCount: buffer.count) { range in
                grid.withUnsafeBufferPointer { nodes in
                    let table = nodes.baseAddress!
                    var i = range.lowerBound
                    while i < range.upperBound {
                        let pixel = SIMD3(pixels[i], pixels[i + 1], pixels[i + 2])
                        let result = Self.adjusted(pixel, grid: table)
                        pixels[i] = result.x
                        pixels[i + 1] = result.y
                        pixels[i + 2] = result.z
                        i += 3
                    }
                }
            }
        }
    }
}

extension PreviewCatalog {
    /// FKCAM001 has no firmware metadata. Supply the exact source RAF version
    /// independently for each frame, including trailing zeroes.
    public func render(_ image: CameraRGB, correction: FrozenCorrection, firmware: String) throws -> PreviewImage {
        guard firmware == correction.firmware else { throw PreviewError.firmwareMismatch }
        guard bundledDigest == FrozenCorrection.digest else { throw PreviewError.invalidCorrection }
        var rgb = try render(image, using: correction.simulation).sRGB
        try correction.apply(to: &rgb)
        return PreviewImage(width: image.width, height: image.height, sRGB: rgb)
    }
}
