import Foundation

extension RecipeArchive {
    /// Recover only settings supported by the structured extraction. Never infer a
    /// camera mode by searching warning prose, filenames or capture metadata.
    public static func project(_ source: ExtractedRecipe) -> Projection {
        guard var recipe = source.recipe else {
            var losses = source.fieldNotes
            if !losses.contains(where: { $0.field == "film_sim" }) {
                losses.append(.init(field: "film_sim", kind: .unrepresentable,
                                    reason: "No recognized recipe was extracted."))
            }
            return Projection(archive: nil, losses: losses)
        }
        var extras = Extras(monoWarmCool: source.monoWarmCool, monoMagentaGreen: source.monoMagentaGreen)
        var losses: [ExtractionNote] = []
        var refused = false
        func reject(_ key: String, _ detail: String) {
            refused = true
            losses.append(.init(field: key, kind: .unrepresentable, reason: detail))
        }
        func applied(_ field: String, _ value: String) {
            losses.append(.init(field: field, kind: .dropped, sourceValue: value,
                                reason: "Auto is preserved. The per-frame applied level remains in the source."))
        }
        for (field, value) in [("mono_wc", extras.monoWarmCool), ("mono_mg", extras.monoMagentaGreen)] {
            if let value, !(-18...18).contains(value) { reject(field, "Tint must be in -18…18.") }
        }
        if let priority = source.dRangePriority {
            switch priority {
            case "Auto (Weak)", "Auto (Strong)":
                extras.dRangePriority = .auto
                applied("applied_d_range_priority", priority == "Auto (Weak)" ? "Weak" : "Strong")
            default:
                extras.dRangePriority = Priority(rawValue: priority)
                if extras.dRangePriority == nil { reject("d_range_priority", "Unknown or incomplete priority mode.") }
            }
        }

        // Reconcile the original extraction with the current carrier. A caller
        // may have edited either one since extraction. Reject stale overrides.
        let byField = Dictionary(grouping: source.fieldNotes, by: \.field)
        for note in source.fieldNotes {
            let unique = byField[note.field]?.count == 1
            switch (note.field, note.kind) {
            case ("white_balance", .unrepresentable):
                guard let value = note.sourceValue.flatMap(WhiteBalanceOverride.init(rawValue:)) else {
                    refused = true
                    losses.append(note)
                    continue
                }
                guard unique, recipe.whiteBalance == .auto, note.resolvedValue == recipe.whiteBalance.rawValue else {
                    reject("white_balance", "Conflicting white balance override or edited fallback.")
                    continue
                }
                extras.whiteBalance = value
            case ("dynamic_range", .overridden):
                // The extractor also records a default if the applied DR is
                // absent. Keep that note and still recover a known menu mode.
                guard note.sourceValue == "Auto", note.resolvedValue == recipe.dynamicRange.rawValue,
                      extras.dynamicRange == nil else {
                    reject("dynamic_range", "Conflicting Auto mode or applied range.")
                    continue
                }
                extras.dynamicRange = .auto
                if recipe.dynamicRange != .dr100 {
                    applied("applied_dynamic_range", recipe.dynamicRange.rawValue)
                    recipe.dynamicRange = .dr100
                }
            case ("d_range_priority", .dropped), ("mono_wc", .dropped), ("mono_mg", .dropped):
                let value: String?
                switch note.field {
                case "d_range_priority": value = source.dRangePriority
                case "mono_wc": value = extras.monoWarmCool.map(String.init)
                default: value = extras.monoMagentaGreen.map(String.init)
                }
                if !unique || value == nil || note.sourceValue != value || note.resolvedValue != nil {
                    reject(note.field, "Conflicting extraction and stored value.")
                }
            default:
                losses.append(note)
                if note.kind == .unmapped || note.kind == .unrepresentable { refused = true }
            }
        }
        let documented = Set(source.fieldNotes.map(\.reason))
        if source.warnings.contains(where: { !documented.contains($0) }) {
            losses.append(.init(field: "warnings", kind: .dropped,
                                reason: "Review unstructured warnings in the original extraction."))
        }
        if !source.unmappedTags.isEmpty && !losses.contains(where: { $0.kind == .unmapped }) {
            reject("unmapped_tags", "The extraction reports unknown camera settings.")
        }
        guard !refused else { return Projection(archive: nil, losses: losses) }
        return projected(recipe, extras: extras, losses: losses)
    }
}
