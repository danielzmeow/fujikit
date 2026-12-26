import Foundation
import FujiKit
import FujiPreviewKit

struct Photo: Sendable {
    let sample: PreviewSample
    let raf: Data
}

enum StudioError: Error, Equatable {
    case invalidSample, unexpectedBody, incompleteRender, incompleteRun
    case unappliedSettings([String])
    case failed(PreviewStage, PreviewSessionError)
}

/// A decision about what to show and what can be requested, derived from
/// one immutable archive. A film simulation alone cannot reproduce a recipe.
struct Selection: Sendable {
    let archive: RecipeArchive

    var lookID: String {
        archive.recipe.filmSim.rawValue.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "+", with: "-")
    }

    var unmodeled: [String] {
        ["grain", "color_chrome", "color_chrome_fx_blue", "white_balance", "kelvin",
         "wb_shift_r", "wb_shift_b", "dynamic_range", "highlight", "shadow", "color",
         "sharpness", "noise_reduction", "clarity"]
            + archive.downgradeLosses.map { "extras." + $0.field }
    }

    func settings() throws -> RenderSettings {
        // Do not substitute an archive's fallback values for explicit extras.
        let recipe = try archive.downgrade()
        let settings = RenderSettings(recipe: recipe)
        if recipe.kelvin != 0 && settings.kelvin != recipe.kelvin {
            throw StudioError.unappliedSettings(["kelvin"])
        }
        try settings.validate()
        return settings
    }

    static func checkedProfile(_ settings: RenderSettings, base: D185Profile) throws -> D185Profile {
        let patch = try D185Patch.apply(settings, to: base, layout: .full)
        guard patch.fieldNotes.isEmpty, patch.notes.isEmpty else {
            throw StudioError.unappliedSettings(patch.fieldNotes.map(\.field))
        }
        return patch.profile
    }
}

/// This example accepts a fake transport only. The adapter owns its connection
/// and never stores a CameraLink or FujiRawConverter outside its workflow.
@MainActor
final class Studio {
    private let editor: InteractivePreview
    private let session: SharedCameraSession
    private let originals: [String: Data]
    private let firstID: String
    private var latest: (id: UUID, selection: Selection)?

    init(catalog: PreviewCatalog, photos: [Photo], camera: FakeRawConvCamera,
         update: @escaping @MainActor @Sendable (PreviewUpdate) -> Void) throws {
        guard let first = photos.first, photos.allSatisfy({ RAFHeader.model($0.raf) == "X100VI" }) else {
            throw StudioError.invalidSample
        }
        editor = try InteractivePreview(catalog: catalog, samples: photos.map(\.sample), onUpdate: update)
        // InteractivePreview has checked uniqueness before building this index.
        originals = Dictionary(uniqueKeysWithValues: photos.map { ($0.sample.id, $0.raf) })
        firstID = first.sample.id
        session = SharedCameraSession(transport: camera, rawTiming: .init(pollInterval: .milliseconds(1)))
    }

    @discardableResult
    func select(_ selection: Selection) -> UUID {
        let id = editor.submit(.look(selection.lookID))
        latest = (id, selection)
        return id
    }

    /// The only opt-in point. Bind both the RAF and the patch to this edit.
    func refine(_ id: UUID) throws -> Bool {
        guard let latest, latest.id == id else { return false }
        let settings = try latest.selection.settings()
        return editor.refine(id) { [session, originals, firstID] sample in
            guard let raf = originals[sample.id] else { throw StudioError.invalidSample }
            if sample.id == firstID {
                let model = try await session.withSlots { link in await link.deviceInfo?.model }
                guard model == "X100VI" else { throw StudioError.unexpectedBody }
            }
            try Task.checkCancellation()
            return try await session.withRAW { converter, info in
                guard info.model == "X100VI", info.firmware == sample.firmware, info.usbMode == 6 else {
                    throw StudioError.unexpectedBody
                }
                let load = try await converter.loadRaf(data: raf)
                let profile = try Selection.checkedProfile(settings, base: load.profile)
                try Task.checkCancellation()
                let result = try await converter.render(profile: profile, start: .one)
                guard result.kind == .jpeg, !result.thumbnail,
                      result.steps.last?.name == "delete" else { throw StudioError.incompleteRender }
                return result.data
            }
        }
    }

    func close() async {
        latest = nil
        editor.cancel()
        await session.close()
    }
}
