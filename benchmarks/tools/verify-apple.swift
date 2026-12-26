// macOS only. Run: swift tools/verify-apple.swift FOLDER
// Input is the v1 output of fujibench sensor --keep-fixtures. No camera access.
// This checks synthetic geometry and repeat placement, not Fujifilm color rendering.
import Foundation
import CoreImage
import CryptoKit

struct Summary: Decodable {
    struct Page: Decodable { let id, fixture_sha256: String }
    let format: String
    let synthetic, camera_tested, retained: Bool
    let results: [Page]
}

func require(_ yes: Bool, _ message: String) throws {
    if !yes { throw Failure(message: message) }
}
struct Failure: Error { let message: String }
func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func read(_ url: URL, limit: Int) throws -> Data {
    let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    try require(meta.isRegularFile == true && meta.isSymbolicLink == false &&
                (meta.fileSize ?? Int.max) <= limit, "Expected regular local files.")
    return try Data(contentsOf: url)
}

typealias RGB = SIMD3<Float>
typealias Chart = [SIMD3<UInt16>: RGB]

// Read labels independently of the Python measurements. In each 36×22 chart
// grid, controls and unused cells repeat. Only the actual test colors occur once.
func chart(_ data: Data, sample: (Int, Int) -> RGB) -> Chart {
    var values = Chart()
    var duplicates = Set<SIMD3<UInt16>>()
    data.withUnsafeBytes { bytes in
        for row in 0..<22 {
            for col in 0..<36 {
                let x = 198 + 210 * col, y = 390 + 210 * row
                // First row of the central X-Trans tile is G G R G G B.
                func code(_ dx: Int) -> UInt16 {
                    let i = 5_777_920 + 2 * (7872 * y + x + dx)
                    return UInt16(bytes[i]) | UInt16(bytes[i+1]) << 8
                }
                let key = SIMD3(code(2), code(0), code(5))
                if values.updateValue(sample(x+3, y+3), forKey: key) != nil { duplicates.insert(key) }
            }
        }
    }
    return values.filter { !duplicates.contains($0.key) }
}

func matches(_ a: Chart, _ b: Chart, count: Int) throws -> Int {
    try require(a.count == count && a.keys == b.keys, "Unexpected chart colors.")
    var hits = 0
    for (key, rgb) in a {
        func distance(_ other: RGB) -> Float {
            let delta = rgb - other
            return (delta * delta).sum()
        }
        let own = distance(b[key]!)
        if b.allSatisfy({ $0.key == key || distance($0.value) > own }) { hits += 1 }
    }
    return hits
}

func verify(_ folder: URL) throws {
    let json = try read(folder.appendingPathComponent("summary.json"), limit: 1_000_000)
    let summary = try JSONDecoder().decode(Summary.self, from: json)
    let ids = ["geometry", "flat", "tone-edge", "train-a", "train-b", "holdout-a", "holdout-b"]
    let manifest = summary.results.map { "\($0.id)=\($0.fixture_sha256)" }.sorted().joined(separator: "\n")
    // Pin the v1 fixtures independently of the supplied summary and never use
    // a path from it. Any change to the synthetic plan needs a fresh review.
    try require(summary.format == "fujibench.sensor.v1" && summary.synthetic &&
                !summary.camera_tested && summary.retained &&
                summary.results.map(\.id).sorted() == ids.sorted() &&
                hash(Data(manifest.utf8)) == "60ad79578ea31b94e9d1c0d6cdbd18eda660ca544214c65ffc18ef81ba0c876c",
                "Expected the pinned v1 summary with all seven retained fixtures.")
    let ctx = CIContext(options: [.cacheIntermediates: false])
    let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    func render(_ image: CIImage, divisor: CGFloat) throws -> [Float] {
        let scaled = image.transformed(by: CGAffineTransform(scaleX: 1/divisor, y: 1/divisor))
        let w = Int(scaled.extent.width), h = Int(scaled.extent.height)
        var pixels = [Float](repeating: .nan, count: w*h*4)
        pixels.withUnsafeMutableBytes {
            ctx.render(scaled, toBitmap: $0.baseAddress!, rowBytes: w*16,
                       bounds: scaled.extent, format: .RGBAf, colorSpace: space)
        }
        try require(pixels.allSatisfy(\.isFinite), "Incomplete Core Image render.")
        return pixels
    }
    var previews = Set<String>(), outputs = Set<String>(), charts = [String: Chart]()
    for id in ids {
        try autoreleasepool {
            let data = try read(folder.appendingPathComponent(id + ".raf.fixture"), limit: 87_583_744)
            try require(data.count == 87_583_744 &&
                        hash(data.prefix(5_777_920)) == "07fbb173d5f349b352a68b0f54ad260f4705d54dd26ccb4960157219a1f8db89" &&
                        hash(data) == summary.results.first(where: { $0.id == id })?.fixture_sha256,
                        "Fixture header or file hash mismatch.")
            guard let raw = CIRAWFilter(imageData: data, identifierHint: nil),
                  let version = raw.supportedDecoderVersions.first(where: { $0.rawValue == "8" })
            else { throw Failure(message: "X100VI Core Image decoder v8 unavailable.") }
            raw.decoderVersion = version
            raw.isDraftModeEnabled = false
            raw.boostAmount = 0
            if raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = false }
            if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
            guard let image = raw.outputImage, let preview = raw.previewImage,
                  raw.orientation.rawValue == 8, raw.nativeSize == CGSize(width: 7728, height: 5152),
                  image.extent == CGRect(x: 0, y: 0, width: 5152, height: 7728),
                  preview.extent.size == CGSize(width: 4416, height: 2944)
            else { throw Failure(message: "Unexpected RAW geometry, orientation or preview.") }
            let pixels = try render(image, divisor: 4)
            outputs.insert(pixels.withUnsafeBytes { hash(Data($0)) })
            previews.insert(try render(preview, divisor: 8).withUnsafeBytes { hash(Data($0)) })
            // EXIF 8 rotates counterclockwise. Average a central 32×32 sensor
            // region at quarter resolution using the nominal crop origin.
            func sample(_ x: Int, _ y: Int) -> RGB {
                let col = (y-24)/4, row = 1932 - (x-12)/4
                var rgb = RGB.zero
                for j in row-4..<row+4 {
                    for i in col-4..<col+4 {
                        let k = (j*1288+i)*4
                        rgb += RGB(pixels[k], pixels[k+1], pixels[k+2])
                    }
                }
                return rgb / 64
            }
            if id == "geometry" {
                for (n, signs) in [(1,1), (-1,1), (-1,-1), (1,-1)].enumerated() {
                    for i in 0..<4 {
                        let x = 3876 - signs.0 * (3504 - 312*(i%2))
                        let y = 2598 - signs.1 * (2244 - 312*(i/2))
                        try require((sample(x,y).y > 0.5) == (i <= n), "Corner pattern mismatch.")
                    }
                }
            } else if id.hasPrefix("train-") || id.hasPrefix("holdout-") {
                charts[id] = chart(data, sample: sample)
            }
        }
    }
    try require(previews.count == 1 && outputs.count == 7, "Unexpected preview or RAW render hashes.")
    let train = try matches(charts["train-a"]!, charts["train-b"]!, count: 729)
    let holdout = try matches(charts["holdout-a"]!, charts["holdout-b"]!, count: 512)
    print("Core Image v8 · 7 distinct RAW renders · 1 shared preview · EXIF 8 · 16 corner checks")
    print("Unique nearest RGB matches between placements · train \(train)/729 · holdout \(holdout)/512")
    try require(train == 729 && holdout == 512, "Some repeats did not uniquely match.")
    print("Synthetic placement check only. No camera or film simulation tested.")
}

do {
    try require(CommandLine.arguments.count == 2, "Usage: swift tools/verify-apple.swift FOLDER")
    try verify(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
} catch {
    print((error as? Failure)?.message ?? "Cannot read retained fixtures or summary.")
    exit(1)
}
