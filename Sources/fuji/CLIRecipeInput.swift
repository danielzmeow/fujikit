#if os(macOS)
import Foundation
import FujiKit

/// Keep v1-only callers strict. An archive's embedded recipe can contain fallback
/// values and cannot be used on its own without reviewing the extra settings.
enum CLIRecipeInput {
    private struct Header: Decodable { let format: String }

    static let archiveMessage = """
        This file declares Recipe Archive v2. Use fuji recipe-archive check <file.json> to validate it and review what v1 would lose. \
        Keep the original. To request a separate v1 recipe, see fuji recipe-archive --help.
        """

    static func checked(_ data: Data) throws -> Data {
        if (try? JSONDecoder().decode(Header.self, from: data))?.format == RecipeArchive.format {
            throw CameraError.invalid(archiveMessage)
        }
        return data
    }

    static func read(_ path: String) throws -> Data {
        try checked(Data(contentsOf: URL(fileURLWithPath: path)))
    }

    static func fields(_ path: String) throws -> [SlotFields] {
        try SlotDiff.loadSlotFields(from: read(path), pathLabel: path)
    }
}
#endif
