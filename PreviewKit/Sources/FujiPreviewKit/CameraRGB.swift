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
        self.width = width
        self.height = height
        linearRGB = try data.normalizedFloats(at: 16, invalid: .invalidSamples)
    }
}

/// An approximate rendered preview with normalized, encoded sRGB samples.
public struct PreviewImage: Sendable {
    public let width: Int
    public let height: Int
    public let sRGB: [Float]

    /// A distinct output magic prevents direct reapplication as camera RGB.
    public func interchange() -> Data {
        var bytes = Data(count: 16 + sRGB.count * 4)
        bytes.withUnsafeMutableBytes { destination in
            destination.copyBytes(from: "FKSRG001".utf8)
            destination.storeBytes(of: UInt32(width).littleEndian, toByteOffset: 8, as: UInt32.self)
            destination.storeBytes(of: UInt32(height).littleEndian, toByteOffset: 12, as: UInt32.self)
            #if _endian(little)
            sRGB.withUnsafeBytes { destination[16...].copyBytes(from: $0) }
            #else
            for (i, value) in sRGB.enumerated() {
                destination.storeBytes(of: value.bitPattern.littleEndian, toByteOffset: 16 + i * 4, as: UInt32.self)
            }
            #endif
        }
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

    func normalizedFloats(at offset: Int, invalid: PreviewError) throws -> [Float] {
        try withUnsafeBytes { bytes in
            let count = (bytes.count - offset) / 4
            return try [Float](unsafeUninitializedCapacity: count) { output, initialized in
                for i in 0..<count {
                    let bits = bytes.loadUnaligned(fromByteOffset: offset + i * 4, as: UInt32.self)
                    let value = Float(bitPattern: UInt32(littleEndian: bits))
                    guard value.isFinite, value >= 0, value <= 1 else {
                        initialized = i
                        throw invalid
                    }
                    output[i] = value
                }
                initialized = count
            }
        }
    }
}
