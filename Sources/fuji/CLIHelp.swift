#if os(macOS)
import Foundation

/// Resolve help before per-command parsers, transport discovery or stdin reads.
/// In particular, never treat "backup --help" as a request to save a backup.
@MainActor
enum CLIHelp {
    struct Response: Equatable {
        let text: String
        let status: Int32

        init(_ text: String, status: Int32 = 0) {
            self.text = text
            self.status = status
        }
    }

    static func resolve(_ args: [String]) -> Response? {
        let invalid = Response("Use fuji help <command> or fuji help all.", status: 2)
        if args.contains(where: {
            ($0.hasPrefix("--help") && $0 != "--help" && $0 != "--help-all") || $0.hasPrefix("-h=")
        }) {
            return invalid
        }
        let flags: Set<String> = ["--help", "-h"]
        if args.contains("--help-all") { return Response(CLI.usage) }
        let topic: String
        if args.first == "help" {
            guard args.count <= 2 else { return invalid }
            topic = args.dropFirst().first ?? "help"
        } else {
            guard args.contains(where: flags.contains) else { return nil }
            topic = CLI.Options(args).command
        }
        switch topic {
        case "help", "--help", "-h", "all": return Response(CLI.usage)
        case "version", "--version", "-V": return Response("fuji --version, -V   Print the fuji version.")
        default:
            guard let text = detail(topic) else { return invalid }
            return Response(text)
        }
    }

    /// Keep specialized help intact, including shared group options and warnings.
    static func detail(_ topic: String) -> String? {
        switch topic {
        case "recipe-archive": return RecipeArchiveCommands.usage
        case "recipe-check": return CLI.recipeCheckUsage
        case "project": return CLI.projectUsage
        case "apply-proposal": return CLI.applyProposalUsage
        case "map-codes": return MapCodesCLI.usage
        case "qualify-guide": return QualificationGuide.usage
        case "qualify-usb": return QualifyCLI.usage
        case "develop": return DevelopCLI.usage
        case "shoot": return ShootCLI.usage
        case "set": return SetCLI.usage
        case "look-counts": return LookCountsCLI.usage
        case "rawconv": return RawConvCLI.usage
        case _ where BLETrialCLI.commands.contains(topic): return BLETrialCLI.usage
        case _ where LiveCLI.commands.contains(topic): return LiveCLI.usage
        case _ where ImportCLI.commands.contains(topic): return ImportCLI.usage
        case _ where SettingsMapCLI.commands.contains(topic): return SettingsMapCLI.usage
        default:
            // The reference has two-space command rows and indented continuation lines.
            // Include all forms of a command (e.g. restore and restore --slot).
            var rows: [String] = []
            var include = false
            for line in CLI.usage.split(separator: "\n") {
                if !line.hasPrefix("    ") {
                    include = line.hasPrefix("  ") && line.split(separator: " ").first.map(String.init) == topic
                }
                if include { rows.append(line.hasPrefix("    ") ? String(line) : "fuji " + line.dropFirst(2)) }
            }
            return rows.isEmpty ? nil : rows.joined(separator: "\n")
        }
    }
}
#endif
