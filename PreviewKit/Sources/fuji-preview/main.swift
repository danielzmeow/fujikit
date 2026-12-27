import Foundation
import FujiPreviewKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

let usage = """
Offline X100VI color approximations
  fuji-preview list
  fuji-preview demo
  fuji-preview demo LOOK OUTPUT
  fuji-preview render LOOK INPUT.fkrgb OUTPUT
  fuji-preview correct PROFILE.json FIRMWARE INPUT.fkrgb OUTPUT
Use a new .ppm or .fksrgb output file. Apple platforms also support .png.
The input must be FKCAM001 linear camera RGB. JPEG, PNG and RAF are not accepted.
"""

struct CommandError: Error { let message: String }

func gradient() throws -> CameraRGB {
    let w = 768, h = 384
    var data = [Float]()
    data.reserveCapacity(w * h * 3)
    for y in 0..<h {
        for x in 0..<w {
            let u = Float(x) / Float(w - 1), v = Float(y % 96) / 95
            switch y / 96 {
            case 0: data.append(contentsOf: [u, u, u])
            case 1: data.append(contentsOf: [u, v, 0.18])
            case 2: data.append(contentsOf: [0.18, u, v])
            default: data.append(contentsOf: [v, 0.18, u])
            }
        }
    }
    return try CameraRGB(model: "X100VI", width: w, height: h, linearRGB: data)
}

func encode(_ image: PreviewImage, format: String) throws -> Data {
    if format == "fksrgb" { return image.interchange() }
    var pixels = Data(count: image.sRGB.count)
    try pixels.withUnsafeMutableBytes { bytes in
        // The synchronous tile loop assigns each output byte exactly once.
        nonisolated(unsafe) let output = bytes.bindMemory(to: UInt8.self).baseAddress!
        try forEachRGBTile(sampleCount: bytes.count) { range in
            image.sRGB.withUnsafeBufferPointer { samples in
                for i in range {
                    output[i] = UInt8(clamping: Int((samples[i] * 255).rounded()))
                }
            }
        }
    }
    if format == "ppm" {
        var data = Data("P6\n\(image.width) \(image.height)\n255\n".utf8)
        data.append(pixels)
        return data
    }
    #if canImport(ImageIO)
    if format == "png" {
        let output = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: pixels as CFData),
              let bitmap = CGImage(width: image.width, height: image.height,
                                   bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: image.width * 3,
                                   space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                   provider: provider, decode: nil, shouldInterpolate: false,
                                   intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
        else { throw CommandError(message: "Could not encode PNG.") }
        CGImageDestinationAddImage(destination, bitmap, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CommandError(message: "Could not encode PNG.")
        }
        return output as Data
    }
    #endif
    throw CommandError(message: "Unsupported output format.\n" + usage)
}

func run(_ args: [String]) throws {
    if args.isEmpty || args == ["--help"] { print(usage); return }
    guard args == ["list"] || args == ["demo"] ||
          (args.count == 3 && args[0] == "demo") || (args.count == 4 && args[0] == "render") ||
          (args.count == 5 && args[0] == "correct")
    else { throw CommandError(message: usage) }
    let catalog = try PreviewCatalog.bundled()
    if args == ["list"] {
        for look in catalog.looks { print("\(look.id)\t\(look.name)") }
        return
    }
    if args == ["demo"] {
        let gray = try CameraRGB(model: "X100VI", width: 1, height: 1, linearRGB: [0.18, 0.18, 0.18])
        print("Synthetic 18% gray · approximate encoded sRGB")
        for look in catalog.looks {
            let pixel = try catalog.render(gray, using: look.id)
            print("\(look.id)\t\(pixel.sRGB)")
        }
        return
    }
    let input: CameraRGB
    if args[0] == "demo" {
        input = try gradient()
    } else {
        let url = URL(fileURLWithPath: args[args.count - 2])
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard meta.isRegularFile == true, (meta.fileSize ?? Int.max) <= 144_000_016 else {
            throw PreviewError.incompatibleInput
        }
        input = try CameraRGB(interchange: Data(contentsOf: url))
    }
    let result: PreviewImage
    let label: String
    if args[0] == "correct" {
        let url = URL(fileURLWithPath: args[1])
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard meta.isRegularFile == true, (meta.fileSize ?? Int.max) <= 1_048_576 else {
            throw PreviewError.invalidCorrection
        }
        let correction = try FrozenCorrection(json: Data(contentsOf: url))
        result = try catalog.render(input, correction: correction, firmware: args[2])
        label = correction.simulation + " + frozen correction"
    } else {
        result = try catalog.render(input, using: args[1])
        label = args[1]
    }
    let output = URL(fileURLWithPath: args[args.count - 1])
    let data = try encode(result, format: output.pathExtension.lowercased())
    // Keep local previews private on POSIX file systems.
    #if canImport(Darwin) || canImport(Glibc)
    let previousMask = umask(0o077)
    defer { umask(previousMask) }
    #endif
    try data.write(to: output, options: .withoutOverwriting)
    print("Approximate preview · \(label) · \(result.width) × \(result.height)")
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    let message = (error as? CommandError)?.message ?? (error as? PreviewError)?.description
        ?? "Could not read the input or create the output. Choose a new destination."
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
