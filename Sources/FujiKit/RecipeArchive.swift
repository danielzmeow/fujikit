import Foundation

/// A portable look with explicitly recorded settings beyond Recipe Exchange v1.
/// Use decode(_:) and encoded() for strict interchange. This type grants no device access.
public struct RecipeArchive: Equatable, Sendable {
    public static let format = "fujikit.recipe-archive.v2"

    public enum WhiteBalanceOverride: String, Codable, Sendable {
        case autoWhitePriority = "Auto White Priority"
        case underwater = "Underwater"
    }

    public enum DynamicRangeOverride: String, Codable, Sendable {
        case auto = "Auto"
    }

    public enum Priority: String, Codable, Sendable {
        case off = "Off"
        case weak = "Weak"
        case strong = "Strong"
        case auto = "Auto"
    }

    /// Absence means unknown or unspecified. Explicit Off and zero survive round trips.
    public struct Extras: Codable, Equatable, Sendable {
        public var whiteBalance: WhiteBalanceOverride?
        public var dynamicRange: DynamicRangeOverride?
        public var smoothSkin: Effect?
        public var dRangePriority: Priority?
        public var monoWarmCool: Int?
        public var monoMagentaGreen: Int?

        public init(
            whiteBalance: WhiteBalanceOverride? = nil, dynamicRange: DynamicRangeOverride? = nil,
            smoothSkin: Effect? = nil, dRangePriority: Priority? = nil,
            monoWarmCool: Int? = nil, monoMagentaGreen: Int? = nil
        ) {
            self.whiteBalance = whiteBalance
            self.dynamicRange = dynamicRange
            self.smoothSkin = smoothSkin
            self.dRangePriority = dRangePriority
            self.monoWarmCool = monoWarmCool
            self.monoMagentaGreen = monoMagentaGreen
        }

        enum CodingKeys: String, CodingKey {
            case whiteBalance = "white_balance", dynamicRange = "dynamic_range"
            case smoothSkin = "smooth_skin", dRangePriority = "d_range_priority"
            case monoWarmCool = "mono_wc", monoMagentaGreen = "mono_mg"
        }
    }

    /// The v1 carrier, including fallback values. Use downgrade() to check for losses.
    public let recipe: Recipe
    public let extras: Extras
    public var effectiveWhiteBalance: String { extras.whiteBalance?.rawValue ?? recipe.whiteBalance.rawValue }
    public var effectiveDynamicRange: String { extras.dynamicRange?.rawValue ?? recipe.dynamicRange.rawValue }

    public init(recipe: Recipe, extras: Extras = Extras()) throws {
        try recipe.validate()
        guard extras.whiteBalance == nil || recipe.whiteBalance == .auto else {
            throw CameraError.invalid("extras.white_balance requires recipe.white_balance Auto.")
        }
        guard extras.dynamicRange == nil || recipe.dynamicRange == .dr100 else {
            throw CameraError.invalid("extras.dynamic_range requires recipe.dynamic_range DR100.")
        }
        for (key, dial) in [("mono_wc", extras.monoWarmCool), ("mono_mg", extras.monoMagentaGreen)] {
            if let dial, !(-18...18).contains(dial) {
                throw CameraError.invalid("extras.\(key) must be an integer in -18…18.")
            }
        }
        self.recipe = recipe
        self.extras = extras
    }

    private struct Envelope: Codable {
        let format: String
        let recipe: Recipe
        let extras: Extras
    }

    /// Strict UTF-8 JSON, one complete v1 recipe including why, no extension bag.
    public static func decode(_ data: Data) throws -> RecipeArchive {
        let count = try RecipeExchange.checkSyntax(data)
        let normalized = shorteningFractions(in: data)
        let root = try JSONSerialization.jsonObject(with: normalized)
        let wire = try JSONDecoder().decode(Envelope.self, from: normalized)
        guard wire.format == format else { throw CameraError.invalid("Unknown recipe archive format.") }
        let archive = try RecipeArchive(recipe: wire.recipe, extras: wire.extras)
        let output = try JSONSerialization.jsonObject(with: archive.encoded())
        guard try RecipeExchange.compare(root, output, at: "$") == count else {
            throw CameraError.invalid("Duplicate JSON member in recipe archive.")
        }
        return archive
    }

    /// Foundation can reject a decimal with a long run of zeroes. checkSyntax
    /// has already bounded the original bytes and checked every fractional
    /// digit. Keep the point and first digit so malformed tokens like 1.0.0
    /// still fail JSON parsing. Leave quoted text and escapes byte-for-byte intact.
    private static func shorteningFractions(in data: Data) -> Data {
        guard data.contains(46) else { return data }
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count)
        var quoted = false, escaped = false, trimZeroes = false
        for byte in data {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else if trimZeroes && byte == 48 {
                continue
            } else {
                quoted = byte == 34
                trimZeroes = bytes.last == 46 && (byte == 48 || byte == 53)
            }
            bytes.append(byte)
        }
        return Data(bytes)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Envelope(format: Self.format, recipe: recipe, extras: extras))
        guard data.count <= RecipeExchange.maximumBytes else {
            throw CameraError.invalid("Encoded recipe archive exceeds 1 MiB.")
        }
        return data
    }

    /// Every explicitly supplied extra is information, including dormant tints and neutral values.
    public var downgradeLosses: [ExtractionNote] {
        var notes: [ExtractionNote] = []
        func loss(_ key: String, _ value: String?, _ fallback: String? = nil) {
            guard let value else { return }
            notes.append(.init(field: key, kind: fallback == nil ? .dropped : .overridden,
                               sourceValue: value, resolvedValue: fallback,
                               reason: fallback.map { "Recipe v1 substitutes \($0) for \(value)." }
                                   ?? "Recipe v1 cannot retain an explicit \(key) setting."))
        }
        loss("white_balance", extras.whiteBalance?.rawValue, recipe.whiteBalance.rawValue)
        loss("dynamic_range", extras.dynamicRange?.rawValue, recipe.dynamicRange.rawValue)
        loss("smooth_skin", extras.smoothSkin?.rawValue)
        loss("d_range_priority", extras.dRangePriority?.rawValue)
        loss("mono_wc", extras.monoWarmCool.map(String.init))
        loss("mono_mg", extras.monoMagentaGreen.map(String.init))
        return notes
    }

    public func downgrade(allowLossy: Bool = false) throws -> Recipe {
        let notes = downgradeLosses
        guard allowLossy || notes.isEmpty else {
            throw CameraError.invalid("Recipe v1 would lose: " + notes.map(\.field).joined(separator: ", "))
        }
        return recipe
    }

    /// Conversion boundaries retain field-level reasons for omissions and for refusal.
    public struct Projection: Sendable, Equatable {
        public let archive: RecipeArchive?
        public let losses: [ExtractionNote]

        /// Explicit consent accepts only documented substitutions, never a failed conversion.
        public func requireArchive(allowLossy: Bool = false) throws -> RecipeArchive {
            guard let archive, allowLossy || losses.isEmpty else {
                throw CameraError.invalid("Cannot project the source without loss: " + losses.map(\.field).joined(separator: ", "))
            }
            return archive
        }
    }
}
