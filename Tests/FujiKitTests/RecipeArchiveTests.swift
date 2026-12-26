import Foundation
import Testing
import FujiKit

@Suite("Recipe Archive v2")
struct RecipeArchiveTests {
    private let base = Recipe(
        name: "Blue Hour", filmSim: .classicChrome, grain: .weakSmall,
        colorChrome: .strong, colorChromeFxBlue: .weak, wbShiftR: 2, wbShiftB: -3,
        highlight: -0.5, shadow: 1.5, color: 2, sharpness: -1, noiseReduction: -4, clarity: 3
    )

    private func slot(_ overrides: [UInt16: Int] = [:], omitting: Set<UInt16> = []) -> SlotSnapshot {
        let original = SlotEncoder.writes(for: base)
            .filter { overrides[$0.propID] == nil && !omitting.contains($0.propID) }
            .map { RawProp(id: $0.propID, bytes: $0.bytes) }
        let extra = overrides.sorted { $0.key < $1.key }.map { RawProp(id: $0.key, bytes: PTPPack.u16($0.value)) }
        return SlotSnapshot(slot: 5, name: base.name, rawProps: original + extra)
    }

    @Test func archiveRoundTripAndLossConsent() throws {
        let extras = RecipeArchive.Extras(whiteBalance: .autoWhitePriority, dynamicRange: .auto,
                                          smoothSkin: .off, dRangePriority: .auto,
                                          monoWarmCool: -18, monoMagentaGreen: 0)
        let archive = try RecipeArchive(recipe: base, extras: extras)
        let data = try archive.encoded()
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains(#""format":"fujikit.recipe-archive.v2""#))
        #expect(json.contains(#""white_balance":"Auto White Priority""#))
        #expect(json.contains(#""white_balance":"Auto""#))
        #expect(json.contains(#""mono_mg":0"#))
        #expect(try RecipeArchive.decode(data) == archive)
        #expect(archive.effectiveWhiteBalance == "Auto White Priority")
        #expect(archive.effectiveDynamicRange == "Auto")
        let losses = archive.downgradeLosses
        #expect(losses.map(\.field) == ["white_balance", "dynamic_range", "smooth_skin",
                                       "d_range_priority", "mono_wc", "mono_mg"])
        #expect(losses[0].resolvedValue == "Auto" && losses[1].resolvedValue == "DR100")
        #expect(losses[2].kind == .dropped && losses[2].sourceValue == "Off")
        #expect(losses[5].sourceValue == "0")
        #expect(throws: (any Error).self) { try archive.downgrade() }
        #expect(try archive.downgrade(allowLossy: true) == base)
        #expect(throws: (any Error).self) { try RecipeExchange.decode(data) }
        let legacy = try RecipeExchange.encode(.recipe(base), omittingWhy: [0])
        #expect(try RecipeExchange.decode(legacy).omittedWhy == [0])
        #expect(throws: (any Error).self) { try RecipeArchive.decode(legacy) }
        let plain = try RecipeArchive(recipe: base)
        #expect(try plain.downgrade() == base)
        #expect(try RecipeArchive.decode(plain.encoded()).extras == .init())
    }

    @Test func strictWire() throws {
        let archive = try RecipeArchive(recipe: base, extras: .init(whiteBalance: .underwater, dynamicRange: .auto,
                                                                    smoothSkin: .strong, monoWarmCool: 1))
        let original = String(decoding: try archive.encoded(), as: UTF8.self)
        let edits = [
            ("archive.v2", "archive.v3"),
            (#""why":"""#, #""why":null"#), (#","why":"""#, ""),
            (#""kelvin":0,"#, ""), (#""kelvin":0"#, #""kelvin":null"#),
            (#""why":"""#, #""why":"","why":"""#),
            (#""mono_wc":1"#, #""mono_wc":1,"mono_\u0077c":1"#),
            (#""extras":{"#, #""extras":{},"extras":{"#),
            (#""extras":{"#, #""future":1,"extras":{"#),
            (#""extras":{"#, #""extras":{"future":1,"#),
            (#""why":"""#, #""why":"","extra":"data""#),
            (#""mono_wc":1"#, #""mono_wc":1.5"#), (#""mono_wc":1"#, #""mono_wc":true"#),
            (#""mono_wc":1"#, #""mono_wc":19"#), (#""mono_wc":1"#, #""mono_wc":-19"#),
            (#""mono_wc":1"#, #""mono_wc":null"#), (#""mono_wc":1"#, #""mono_wc":1e0"#),
            ("-0.5", "-0.50000000000000001"), ("-0.5", "-0.25"), ("-0.5", "-5E-1"),
            ("Underwater", "Auto"), ("Strong", "Auto"),
            (#""white_balance":"Auto""#, #""white_balance":"Daylight""#), ("DR100", "DR200"),
            (#""why":"""#, #""why":"","#)
        ]
        for (old, new) in edits {
            let edited = original.replacingOccurrences(of: old, with: new)
            #expect(edited != original, "Invalid test edit \(old)")
            #expect(throws: (any Error).self, "Accepted \(old) → \(new)") {
                try RecipeArchive.decode(Data(edited.utf8))
            }
        }
        let missing = #"{"format":"fujikit.recipe-archive.v2","recipe":"# + String(
            decoding: try RecipeExchange.encode(.recipe(base)), as: UTF8.self) + "}"
        #expect(throws: (any Error).self) { try RecipeArchive.decode(Data(missing.utf8)) }
        #expect(throws: (any Error).self) { try RecipeArchive.decode(Data([0xef, 0xbb, 0xbf]) + archive.encoded()) }
        #expect(throws: (any Error).self) {
            try RecipeArchive.decode(archive.encoded() + Data(repeating: 32, count: RecipeExchange.maximumBytes))
        }
        var huge = base
        huge.why = String(repeating: "a", count: RecipeExchange.maximumBytes)
        #expect(throws: (any Error).self) { try RecipeArchive(recipe: huge).encoded() }
    }

    @Test func longFractionsOnlyShortenNumericTokens() throws {
        let padding = String(repeating: "0", count: 129)
        var recipe = base
        recipe.name = "0." + padding
        recipe.why = #"An escaped quote " and slash \ before 1.500 and 0.000"# + padding
        let archive = try RecipeArchive(recipe: recipe, extras: .init(monoWarmCool: -4, monoMagentaGreen: 0))
        let canonical = String(decoding: try archive.encoded(), as: UTF8.self)
        func input(_ number: String) -> Data {
            let json = canonical.replacingOccurrences(of: #""mono_wc":-4"#, with: #""mono_wc":"# + number)
                .replacingOccurrences(of: #""mono_mg":0"#, with: #""mono_mg":-0"#)
                .replacingOccurrences(of: #""highlight":-0.5"#, with: #""highlight":-0.5"# + padding)
            return Data(json.utf8)
        }
        let decoded = try RecipeArchive.decode(input("0." + padding))
        #expect(decoded.recipe == recipe)
        #expect(decoded.extras.monoWarmCool == 0 && decoded.extras.monoMagentaGreen == 0)
        #expect(try RecipeArchive.decode(input("-4." + padding)) == archive)
        for bad in [".0", "-.00", "00.00", "+0.00", "0.", "0. 00", "0..00", "0.00.00",
                    "0." + padding + ".0", "0." + padding + "1", "0." + padding + "e1"] {
            #expect(throws: (any Error).self, "Accepted malformed token \(bad)") {
                try RecipeArchive.decode(input(bad))
            }
        }
    }

    @Test func exactByteLimitInsideName() throws {
        let archive = try RecipeArchive(recipe: base, extras: .init(monoMagentaGreen: 0))
        let json = String(decoding: try archive.encoded(), as: UTF8.self)
            .replacingOccurrences(of: #""mono_mg":0"#, with: #""mono_mg":-0"#)
        let name = String(repeating: "x", count: RecipeExchange.maximumBytes - json.utf8.count + base.name.utf8.count)
        let input = Data(json.replacingOccurrences(of: base.name, with: name).utf8)
        #expect(input.count == RecipeExchange.maximumBytes)
        let decoded = try RecipeArchive.decode(input)
        #expect(decoded.recipe.name.utf8.elementsEqual(name.utf8))
        #expect(decoded.extras.monoMagentaGreen == 0)
        #expect(try RecipeArchive.decode(decoded.encoded()) == decoded)
        #expect(throws: (any Error).self) { try RecipeArchive.decode(input + Data([32])) }
    }

    @Test func staleOverridesRefusedOnConstruction() throws {
        var edited = base
        edited.whiteBalance = .daylight
        edited.dynamicRange = .dr400
        #expect(throws: (any Error).self) { try RecipeArchive(recipe: edited, extras: .init(whiteBalance: .underwater)) }
        #expect(throws: (any Error).self) { try RecipeArchive(recipe: edited, extras: .init(dynamicRange: .auto)) }
        #expect(throws: (any Error).self) { try RecipeArchive(recipe: edited, extras: .init(monoMagentaGreen: -19)) }
        let plain = try RecipeArchive(recipe: edited)
        #expect(plain.effectiveWhiteBalance == "Daylight" && plain.effectiveDynamicRange == "DR400")
    }

    @Test func hiddenSlotValuesStayPresent() throws {
        let snapshot = slot([FujiProp.whiteBalance: 0x8020, FujiProp.dynamicRange: 0xffff,
                             FujiProp.colorTemperature: 5300, FujiProp.smoothSkin: 3,
                             FujiProp.dRangePriority: 0x8000, FujiProp.monoWarmCool: -180,
                             FujiProp.monoMagentaGreen: 180])
        let local = RecipeSlotArchive(snapshot)
        let archive = try local.projection.requireArchive()
        #expect(archive.extras == .init(whiteBalance: .autoWhitePriority, dynamicRange: .auto,
                                       smoothSkin: .strong, dRangePriority: .auto,
                                       monoWarmCool: -18, monoMagentaGreen: 18))
        var expected = base
        expected.kelvin = 5300
        #expect(archive.recipe == expected)
        #expect(local.reconstructed() == snapshot)
        let bytes = try archive.encoded()
        #expect(try RecipeArchive.decode(bytes) == archive)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("props") && !text.contains("hex") && !text.contains("slot"))
        let mono = slot([FujiProp.filmSimulation: FilmSimulation.acrosR.code, FujiProp.whiteBalance: 8])
        let stored = try RecipeArchive.project(mono).requireArchive()
        #expect(stored.recipe.filmSim == .acrosR && stored.effectiveWhiteBalance == "Underwater")
        #expect(stored.recipe.wbShiftB == -3 && stored.recipe.color == 2 && stored.recipe.colorChrome == .strong)
    }

    @Test func presenceAndSlotOnlySettings() throws {
        let absent = slot(omitting: [FujiProp.smoothSkin, FujiProp.dRangePriority])
        let empty = try RecipeArchive.project(absent).requireArchive()
        #expect(empty.extras == .init())
        #expect(try empty.downgrade() == base)
        let explicit = try RecipeArchive.project(slot([FujiProp.monoMagentaGreen: 0])).requireArchive()
        #expect(explicit.extras == .init(smoothSkin: .off, dRangePriority: .off, monoMagentaGreen: 0))
        #expect(throws: (any Error).self) { try explicit.downgrade() }
        let known = slot([FujiProp.grain: 7, FujiProp.imageQuality: 4, FujiProp.colorSpace: 1])
        let result = RecipeArchive.project(known)
        #expect(Set(result.losses.map(\.field)) == ["image_quality", "color_space", "grain_size"])
        #expect(throws: (any Error).self) { try result.requireArchive() }
        #expect(try result.requireArchive(allowLossy: true).recipe.grain == .off)
        let mono = slot([FujiProp.filmSimulation: FilmSimulation.acros.code], omitting: [FujiProp.color])
        #expect(RecipeArchive.project(mono).losses.contains { $0.kind == .defaulted && $0.field == "color" })
    }

    @Test func slotValueTables() throws {
        for wb in WhiteBalance.allCases {
            let snapshot = slot([FujiProp.whiteBalance: wb.code, FujiProp.colorTemperature: 6400])
            let result = try RecipeArchive.project(snapshot).requireArchive()
            #expect(result.recipe.whiteBalance == wb && result.recipe.kelvin == 6400)
            #expect(result.extras.whiteBalance == nil)
        }
        for (code, name) in [(0, "Auto"), (65535, "Auto"), (100, "DR100"), (200, "DR200"), (400, "DR400")] {
            let result = try RecipeArchive.project(slot([FujiProp.dynamicRange: code])).requireArchive()
            #expect(result.effectiveDynamicRange == name)
        }
        for (code, name) in [(0, "Off"), (1, "Weak"), (2, "Strong"), (0x8000, "Auto")] {
            let result = try RecipeArchive.project(slot([FujiProp.dRangePriority: code])).requireArchive()
            #expect(result.extras.dRangePriority?.rawValue == name)
        }
    }

    @Test func invalidReadbacksAreRecoverableOnlyAsOriginals() throws {
        var duplicate = slot()
        duplicate.props.append(duplicate.props[0])
        var badWidth = slot()
        badWidth.props[0].hex = "FF"
        var badHex = slot()
        badHex.props[0].hex = "xy20"
        var unknown = slot()
        unknown.props.append(.init(id: 65536, hex: "Ff00"))
        let cases = [duplicate, badWidth, badHex, unknown, slot([FujiProp.whiteBalance: 0x8008]),
                     slot([FujiProp.dRangePriority: 3]), slot([FujiProp.smoothSkin: 4]),
                     slot([FujiProp.monoMagentaGreen: 185]), slot([FujiProp.monoWarmCool: -15]),
                     slot([FujiProp.dynamicRange: 800]), slot([FujiProp.highISONR: 0x1234]),
                     slot([FujiProp.whiteBalance: WhiteBalance.kelvin.code]), slot(omitting: [FujiProp.color])]
        for snapshot in cases {
            let local = RecipeSlotArchive(snapshot)
            let result = local.projection
            #expect(local.reconstructed() == snapshot)
            #expect(result.archive == nil && result.losses.contains { $0.kind == .unrepresentable })
            #expect(throws: (any Error).self) { try result.requireArchive(allowLossy: true) }
        }
    }

    @Test func makerNoteReconciliationAndAppliedLevels() throws {
        for (code, label) in [(1, "Auto White Priority"), (0x600, "Underwater")] {
            let shot = SyntheticJPEG.Shot(note: [0x1002: .shorts([code]), 0x1402: .shorts([0]),
                                                 0x1403: .shorts([200]), 0x1443: .shorts([1]),
                                                 0x1444: .shorts([2]), 0x1049: .sbytes([-6]), 0x104B: .sbytes([0])])
            let jpeg = SyntheticJPEG.make(model: "Synthetic model", dateTimeOriginal: "2026:12:24 12:00:00",
                                          filmMode: 0x600, shot: shot)
            let extracted = try #require(try ExifReader.read(jpeg)?.extractRecipe(name: "Example"))
            let result = RecipeArchive.project(extracted)
            let archive = try result.requireArchive(allowLossy: true)
            #expect(archive.effectiveWhiteBalance == label)
            #expect(archive.recipe.whiteBalance == .auto && archive.recipe.dynamicRange == .dr100)
            #expect(archive.extras.dynamicRange == .auto && archive.extras.dRangePriority == .auto)
            #expect(archive.extras.monoWarmCool == -6 && archive.extras.monoMagentaGreen == 0)
            #expect(archive.extras.smoothSkin == nil)
            let keys = Set(result.losses.map(\.field))
            #expect(keys.isDisjoint(with: ["white_balance", "mono_wc", "d_range_priority", "dynamic_range"]))
            #expect(keys.isSuperset(of: ["applied_dynamic_range", "applied_d_range_priority", "grain"]))
            #expect(throws: (any Error).self) { try result.requireArchive() }
            let text = String(decoding: try archive.encoded(), as: UTF8.self)
            #expect(!text.contains("Synthetic model") && !text.contains("2026:12:24"))
            var stale = extracted
            stale.recipe?.whiteBalance = .shade
            #expect(RecipeArchive.project(stale).archive == nil)
            stale = extracted
            stale.recipe?.dynamicRange = .dr400
            #expect(RecipeArchive.project(stale).archive == nil)
        }
    }

    @Test func strictBackupSelection() throws {
        let target = slot([FujiProp.whiteBalance: 0x8020])
        var other = slot()
        other.slot = 2
        other.name = "Other"
        let backup = SlotBackup(model: "Example model", at: "2026-01-01T00:00:00.000Z",
                                serial: "Synthetic serial", firmware: "1.0", slots: [other, target])
        let bytes = try backup.jsonData()
        let projection = try RecipeArchive.project(backupData: bytes, slot: 5)
        #expect(projection == RecipeArchive.project(target))
        let result = String(decoding: try projection.requireArchive().encoded(), as: UTF8.self)
        #expect(!result.contains("Synthetic serial") && !result.contains("Other") && !result.contains("Example model"))
        #expect(throws: (any Error).self) { try RecipeArchive.project(backupData: bytes, slot: 1) }
        let repeated = SlotBackup(model: "Example", slots: [target, target])
        #expect(throws: (any Error).self) { try RecipeArchive.project(backupData: repeated.jsonData(), slot: 5) }
        let json = String(decoding: try JSONEncoder().encode(backup), as: UTF8.self)
        for (old, new) in [
            (#""slot":5"#, #""slot":1,"sl\u006ft":5"#),
            (#""slot":5"#, #""slot":5,"unknown":true"#),
            (#""slot":2"#, #""slot":2,"future":"ignored""#),
            (#""slot":2"#, #""slot":8"#),
            (#""id":"#, #""id":1,"id":"#),
            (#""id":"#, #""raw":null,"id":"#),
            (#""slots":"#, #""slots":[],"slots":"#),
            (#""slots":"#, #""ignored":0,"slots":"#)
        ] {
            let modified = json.replacingOccurrences(of: old, with: new)
            #expect(modified != json)
            #expect(throws: (any Error).self, "Accepted \(new)") {
                try RecipeArchive.project(backupData: Data(modified.utf8), slot: 5)
            }
        }
    }

    @Test func malformedExtractionsCannotOverrideEdits() throws {
        let note = ExtractionNote(field: "mono_wc", kind: .dropped, sourceValue: "-2", reason: "Synthetic")
        let good = ExtractedRecipe(recipe: base, monoWarmCool: -2, dRangePriority: "Weak", fieldNotes: [note])
        let archive = try RecipeArchive.project(good).requireArchive()
        #expect(archive.extras == .init(dRangePriority: .weak, monoWarmCool: -2))
        let cases = [ExtractedRecipe(recipe: nil), .init(recipe: base, monoWarmCool: 19),
                     .init(recipe: base, monoWarmCool: 2, fieldNotes: [note]),
                     .init(recipe: base, monoWarmCool: -2, fieldNotes: [note, note]),
                     .init(recipe: base, dRangePriority: "Fixed"), .init(recipe: base, unmappedTags: ["unknown"])]
        for source in cases { #expect(RecipeArchive.project(source).archive == nil) }
        let legacy = RecipeArchive.project(.init(recipe: base, warnings: ["Unknown legacy warning"]))
        #expect(legacy.losses.map(\.field) == ["warnings"])
        #expect(throws: (any Error).self) { try legacy.requireArchive() }
    }
}
