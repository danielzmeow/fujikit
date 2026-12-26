#if os(macOS)
import Foundation
import FujiKit

/// File-only commands. Own the entire argument list, including the no-hardware adapter.
@MainActor enum RecipeArchiveCommands {
    private static let usage = """
    fuji recipe-archive check ARCHIVE [--json]
    fuji recipe-archive pack RECIPE
    fuji recipe-archive from-photo PHOTO [--allow-loss]
    fuji recipe-archive from-slot BACKUP 1…7 [--allow-loss]
    fuji recipe-archive unpack ARCHIVE [--allow-loss]
    fuji recipe-archive adapter
    Reads local files or '-' for JSON stdin. Writes converted JSON to stdout and warnings to stderr.
    pack takes a single v1 recipe. check lists what v1 would lose. adapter uses the test protocol.
    No camera connection, slot writes or file changes.
    """

    private struct Report: Encodable {
        let format = RecipeArchive.format
        let whiteBalance: String
        let dynamicRange: String
        let downgradeLosses: [ExtractionNote]
    }

    private static func read(_ path: String) throws -> Data {
        let file = path == "-" ? FileHandle.standardInput :
            try FileHandle(forReadingFrom: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        defer { if path != "-" { try? file.close() } }
        var data = Data()
        let limit = RecipeExchange.maximumBytes
        while data.count <= limit, let chunk = try file.read(upToCount: limit + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
        }
        guard data.count <= limit else { throw CameraError.invalid("Input exceeds 1 MiB.") }
        return data
    }

    private static func warn(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private static func losses(_ notes: [ExtractionNote], allow: Bool) -> Bool {
        guard !notes.isEmpty else { return true }
        for note in notes { warn("\(note.field) — \(note.reason)") }
        if !allow { warn("Refused a lossy conversion. Review the fields before choosing --allow-loss.") }
        return allow
    }

    private static func emit(_ projection: RecipeArchive.Projection, allow: Bool) throws -> Int32 {
        guard projection.archive != nil else {
            for note in projection.losses { warn("\(note.field) — \(note.reason)") }
            warn("Cannot represent this source. Keep the original.")
            return 1
        }
        guard losses(projection.losses, allow: allow) else { return 1 }
        FileHandle.standardOutput.write(try projection.requireArchive(allowLossy: allow).encoded())
        return 0
    }

    static func run(_ arguments: [String]) -> Int32 {
        if arguments == ["--help"] || arguments == ["-h"] { print(usage); return 0 }
        let output = FileHandle.standardOutput
        if arguments == ["adapter"] {
            do {
                let data = try RecipeArchive.decode(read("-")).encoded()
                output.write(Data("archive\n".utf8) + data)
            } catch { print("reject") }
            return 0
        }
        guard arguments.count >= 2, arguments[1] == "-" || !arguments[1].hasPrefix("-") else {
            warn(usage); return 2
        }
        let file = arguments[1], options = Array(arguments.dropFirst(2))
        let allow = options.last == "--allow-loss"
        do {
            switch arguments[0] {
            case "check" where options.isEmpty || options == ["--json"]:
                let archive = try RecipeArchive.decode(read(file))
                let report = Report(whiteBalance: archive.effectiveWhiteBalance,
                                    dynamicRange: archive.effectiveDynamicRange,
                                    downgradeLosses: archive.downgradeLosses)
                if options == ["--json"] { CLI.printJSON(report) }
                else {
                    print("Valid \(report.format) · \(report.whiteBalance) · \(report.dynamicRange)")
                    for note in report.downgradeLosses { print("v1 loses \(note.field) — \(note.reason)") }
                }
            case "pack" where options.isEmpty:
                let input = try RecipeExchange.decode(read(file))
                guard case .recipe(let recipe) = input.document else { warn("Expected a single v1 recipe."); return 1 }
                if !input.omittedWhy.isEmpty { warn("Added the required empty why string.") }
                output.write(try RecipeArchive(recipe: recipe).encoded())
            case "from-slot" where options.count == (allow ? 2 : 1):
                guard let number = Int(options[0]), (1...7).contains(number) else { warn(usage); return 2 }
                let projected = try RecipeArchive.project(backupData: read(file), slot: number)
                return try emit(projected, allow: allow)
            case "from-photo" where file != "-" && (options.isEmpty || options == ["--allow-loss"]):
                let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
                let extracted = try ExifReader.extractRecipe(from: url, name: "Imported")
                return try emit(RecipeArchive.project(extracted), allow: allow)
            case "unpack" where options.isEmpty || options == ["--allow-loss"]:
                let archive = try RecipeArchive.decode(read(file))
                guard losses(archive.downgradeLosses, allow: allow) else { return 1 }
                output.write(try RecipeExchange.encode(.recipe(archive.downgrade(allowLossy: allow))))
            default: warn(usage); return 2
            }
            return 0
        } catch {
            // Never echo paths, arbitrary property names or user text from untrusted input.
            warn("Cannot read or validate the input for recipe-archive \(arguments[0]). See recipe-archive --help.")
            return 1
        }
    }
}
#endif
