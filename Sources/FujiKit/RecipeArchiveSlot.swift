import Foundation

/// A private, read-only companion to portable v2. Only the original is retained,
/// never an editable copy of the projection that could diverge from it.
public struct RecipeSlotArchive: Equatable, Sendable {
    public let original: SlotSnapshot

    public init(_ snapshot: SlotSnapshot) { original = snapshot }

    /// Preserves order, absent fields, unknown codes, malformed entries and slot number.
    public func reconstructed() -> SlotSnapshot { original }

    /// Re-evaluate the original readback, including settings hidden by the active simulation.
    public var projection: RecipeArchive.Projection { RecipeArchive.project(original) }
}

extension RecipeArchive {
    /// Validate a local backup before selecting a slot. The ordinary SlotBackup
    /// decoder remains permissive for legacy clients. Never echo backup contents.
    public static func project(backupData: Data, slot: Int) throws -> Projection {
        let backup: SlotBackup
        do {
            // root → slots → slot → props → property
            let members = try RecipeExchange.checkSyntax(backupData, maximumDepth: 5)
            let input = try JSONSerialization.jsonObject(with: backupData)
            backup = try SlotBackup.decode(backupData)
            let output = try JSONSerialization.jsonObject(with: backup.jsonData())
            guard try RecipeExchange.compare(input, output, at: "$") == members else {
                throw CameraError.invalid("Duplicate backup member.")
            }
        } catch {
            throw CameraError.invalid("Invalid slot backup. Check the JSON, size, duplicate and unknown fields.")
        }
        try SlotBackup.validateTargets(backup.slots.map(\.slot), protected: [])
        guard let snapshot = backup.slots.first(where: { $0.slot == slot }) else {
            throw CameraError.invalid("Requested slot is absent from the backup.")
        }
        return project(snapshot)
    }

    /// Interpret only the C-slot property namespace. This does not generate property writes.
    public static func project(_ snapshot: SlotSnapshot) -> Projection {
        var notes: [ExtractionNote] = []
        var refused = false
        func reject(_ key: String, _ detail: String) {
            refused = true
            notes.append(.init(field: key, kind: .unrepresentable, reason: detail))
        }

        // Avoid rawProps compactMap and PresetValues defaults. A bad hex string,
        // an unknown raw value and a missing field are three different observations.
        let names: [UInt16: String] = [
            FujiProp.imageSize: "image_size", FujiProp.imageQuality: "image_quality",
            FujiProp.dynamicRange: "dynamic_range", FujiProp.dRangePriority: "d_range_priority",
            FujiProp.filmSimulation: "film_sim", FujiProp.monoWarmCool: "mono_wc",
            FujiProp.monoMagentaGreen: "mono_mg", FujiProp.grain: "grain",
            FujiProp.colorChrome: "color_chrome", FujiProp.colorChromeFxBlue: "color_chrome_fx_blue",
            FujiProp.smoothSkin: "smooth_skin", FujiProp.whiteBalance: "white_balance",
            FujiProp.wbShiftR: "wb_shift_r", FujiProp.wbShiftB: "wb_shift_b",
            FujiProp.colorTemperature: "kelvin", FujiProp.highlight: "highlight",
            FujiProp.shadow: "shadow", FujiProp.color: "color", FujiProp.sharpness: "sharpness",
            FujiProp.highISONR: "noise_reduction", FujiProp.clarity: "clarity",
            FujiProp.lensModulationOptimiser: "lens_modulation_optimiser", FujiProp.colorSpace: "color_space",
        ]
        var words: [UInt16: Int] = [:]
        var seen = Set<UInt16>()
        guard (1...7).contains(snapshot.slot) else {
            return Projection(archive: nil, losses: [.init(field: "slot", kind: .unrepresentable,
                                                            reason: "Expected C1 through C7.")])
        }
        for property in snapshot.props {
            guard let id = UInt16(exactly: property.id), let key = names[id] else {
                reject("properties", "The snapshot includes an unknown or non-slot property.")
                continue
            }
            guard seen.insert(id).inserted else {
                reject(key, "Duplicate slot property. No value was selected.")
                continue
            }
            guard property.hex.utf8.count == 4, let bytes = Data(hexString: property.hex) else {
                reject(key, "Expected a two-byte little-endian slot property.")
                continue
            }
            if FujiProp.neverWritten.contains(id) {
                notes.append(.init(field: key, kind: .dropped,
                                   reason: "This output setting remains only in the original slot snapshot."))
            } else {
                words[id] = Int(LE.u16(Array(bytes), 0))
            }
        }

        // The carrier is provisional. A required or invalid value cancels the
        // projection instead of returning any of its initializer defaults.
        var r = Recipe(name: snapshot.name, filmSim: .provia)
        var x = Extras()
        func read(_ id: UInt16, optional: Bool = false, _ apply: (Int) -> Bool) {
            let key = names[id] ?? "properties"
            guard let value = words[id] else {
                if seen.contains(id) || optional { return }
                if r.filmSim.isMonochrome && FujiProp.colorOnly.contains(id) {
                    let fallback = id == FujiProp.colorChrome || id == FujiProp.colorChromeFxBlue ? "Off" : "0"
                    notes.append(.init(field: key, kind: .defaulted, resolvedValue: fallback,
                                       reason: "No stored value for this inactive monochrome field."))
                } else {
                    reject(key, "Required slot property is missing.")
                }
                return
            }
            if !apply(value) { reject(key, "Unsupported slot value or step. Keep the original snapshot.") }
        }

        read(FujiProp.filmSimulation) { code in
            guard let sim = FilmSimulation(code: code) else { return false }
            r.filmSim = sim
            return true
        }
        read(FujiProp.whiteBalance) { code in
            if let wb = WhiteBalance(code: code) { r.whiteBalance = wb }
            else if code == LiveWB.autoWhitePriority.rawValue { x.whiteBalance = .autoWhitePriority }
            else if code == FujiWB.underwater { x.whiteBalance = .underwater }
            else { return false }
            return true
        }
        read(FujiProp.colorTemperature, optional: r.whiteBalance != .kelvin) { k in
            guard (k == 0 && r.whiteBalance != .kelvin) || ((2500...10000).contains(k) && k % 10 == 0) else {
                return false
            }
            r.kelvin = k
            return true
        }
        read(FujiProp.dynamicRange) { code in
            switch code {
            case 0, 0xFFFF: x.dynamicRange = .auto
            case 100: r.dynamicRange = .dr100
            case 200: r.dynamicRange = .dr200
            case 400: r.dynamicRange = .dr400
            default: return false
            }
            return true
        }
        read(FujiProp.dRangePriority, optional: true) { code in
            x.dRangePriority = [0: Priority.off, 1: .weak, 2: .strong, 0x8000: .auto][code]
            return x.dRangePriority != nil
        }
        read(FujiProp.grain) { code in
            guard let grain = [1: Grain.off, 2: .weakSmall, 3: .strongSmall, 4: .weakLarge,
                               5: .strongLarge, 6: .off, 7: .off][code] else { return false }
            r.grain = grain
            if code == 6 || code == 7 {
                notes.append(.init(field: "grain_size", kind: .dropped, sourceValue: code == 6 ? "Small" : "Large",
                                   reason: "The body remembers grain size while grain is Off."))
            }
            return true
        }
        func effect(_ id: UInt16, optional: Bool = false, _ apply: (Effect) -> Void) {
            read(id, optional: optional) { code in
                guard let value = Effect(level: code - 1) else { return false }
                apply(value)
                return true
            }
        }
        effect(FujiProp.smoothSkin, optional: true) { x.smoothSkin = $0 }
        effect(FujiProp.colorChrome) { r.colorChrome = $0 }
        effect(FujiProp.colorChromeFxBlue) { r.colorChromeFxBlue = $0 }
        read(FujiProp.highISONR) { code in
            guard let value = FujiNR.decode[code] else { return false }
            r.noiseReduction = value
            return true
        }
        func dial(_ id: UInt16, _ range: ClosedRange<Int>, step: Int = 10, _ apply: (Int) -> Void) {
            read(id, optional: FujiProp.monoTint.contains(id)) { code in
                let value = Int(Int16(bitPattern: UInt16(code)))
                guard range.contains(value), value.isMultiple(of: step) else { return false }
                apply(value)
                return true
            }
        }
        dial(FujiProp.wbShiftR, -9...9, step: 1) { r.wbShiftR = $0 }
        dial(FujiProp.wbShiftB, -9...9, step: 1) { r.wbShiftB = $0 }
        dial(FujiProp.highlight, -20...40, step: 5) { r.highlight = Double($0) / 10 }
        dial(FujiProp.shadow, -20...40, step: 5) { r.shadow = Double($0) / 10 }
        dial(FujiProp.color, -40...40) { r.color = $0 / 10 }
        dial(FujiProp.sharpness, -40...40) { r.sharpness = $0 / 10 }
        dial(FujiProp.clarity, -50...50) { r.clarity = $0 / 10 }
        dial(FujiProp.monoWarmCool, -180...180) { x.monoWarmCool = $0 / 10 }
        dial(FujiProp.monoMagentaGreen, -180...180) { x.monoMagentaGreen = $0 / 10 }

        guard !refused else { return Projection(archive: nil, losses: notes) }
        return projected(r, extras: x, losses: notes)
    }

    static func projected(_ recipe: Recipe, extras: Extras, losses: [ExtractionNote]) -> Projection {
        do {
            return Projection(archive: try RecipeArchive(recipe: recipe, extras: extras), losses: losses)
        } catch {
            let note = ExtractionNote(field: "recipe", kind: .unrepresentable,
                                      reason: "The source does not form a valid recipe archive.")
            return Projection(archive: nil, losses: losses + [note])
        }
    }
}
