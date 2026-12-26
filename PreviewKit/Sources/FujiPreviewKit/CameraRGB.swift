import Foundation

public enum PreviewError: Error, Equatable, Sendable, CustomStringConvertible {
    case incompatibleInput
    case invalidDimensions
    case invalidSamples
    case tablesUnavailable
    case malformedTables
    case unknownLook
    case invalidCorrection
    case firmwareMismatch

    public var description: String {
        switch self {
        case .incompatibleInput: "Expected X100VI linear camera RGB in the FKCAM001 format."
        case .invalidDimensions: "Invalid preview dimensions or pixel count."
        case .invalidSamples: "Each camera RGB value must be finite and in 0...1."
        case .tablesUnavailable: "The preview table resources are unavailable."
        case .malformedTables: "Incompatible or malformed preview table resources."
        case .unknownLook: "Unknown preview look. Run fuji-preview list for supported IDs."
        case .invalidCorrection: "Expected a compatible frozen fujibench.correction.v1 profile."
        case .firmwareMismatch: "The declared frame firmware must exactly match the correction."
        }
    }
}

/// A contiguous RGB float buffer, in row-major order, with no alpha or padding.
/// The caller must establish the camera, white balance and linear input domain.
/// Numeric validation cannot distinguish correctly encoded data from mislabeled sRGB.
public struct CameraRGB: Sendable {
    public let width: Int
    public let height: Int
    public let linearRGB: [Float]

    public init(model: String, width: Int, height: Int, linearRGB: [Float]) throws {
        guard model == "X100VI" else { throw PreviewError.incompatibleInput }
        try Self.check(width, height, count: linearRGB.count)
        guard linearRGB.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw PreviewError.invalidSamples
        }
        self.width = width
        self.height = height
        self.linearRGB = linearRGB
    }

    private static func check(_ width: Int, _ height: Int, count: Int) throws {
        guard (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 12_000_000, count == width * height * 3 else {
            throw PreviewError.invalidDimensions
        }
    }

    /// FKCAM001 identifies normalized, white-balanced X100VI linear camera RGB.
    public init(interchange data: Data) throws {
        guard data.count >= 16, data.starts(with: "FKCAM001".utf8) else {
            throw PreviewError.incompatibleInput
        }
        let width = data.integer(at: 8), height = data.integer(at: 12)
        guard data.count % 4 == 0 else { throw PreviewError.invalidDimensions }
        try Self.check(width, height, count: (data.count - 16) / 4)
        try self.init(model: "X100VI", width: width, height: height, linearRGB: data.floats(at: 16))
    }
}

/// An approximate rendered preview with normalized, encoded sRGB samples.
public struct PreviewImage: Sendable {
    public let width: Int
    public let height: Int
    public let sRGB: [Float]

    /// A distinct output magic prevents direct reapplication as camera RGB.
    public func interchange() -> Data {
        var bytes = Data("FKSRG001".utf8)
        bytes.reserveCapacity(16 + sRGB.count * 4)
        for size in [width, height] {
            withUnsafeBytes(of: UInt32(size).littleEndian) { bytes.append(contentsOf: $0) }
        }
        #if _endian(little)
        sRGB.withUnsafeBytes { bytes.append(contentsOf: $0) }
        #else
        for v in sRGB {
            withUnsafeBytes(of: v.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        }
        #endif
        return bytes
    }
}

// Callers validate the magic and byte lengths before reading. Offsets here
// are relative to the buffer so Data slices also work.
extension Data {
    func integer(at offset: Int) -> Int {
        withUnsafeBytes { bytes in
            Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
    }

    func floats(at offset: Int) -> [Float] {
        withUnsafeBytes { bytes in
            stride(from: offset, to: bytes.count, by: 4).map { i in
                let bits = bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)
                return Float(bitPattern: UInt32(littleEndian: bits))
            }
        }
    }
}
