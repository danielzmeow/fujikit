#if os(macOS)
import Foundation
import Testing
import FujiKit
@testable import fuji

@Suite("Offline command help and recipe handoff")
@MainActor
struct CLIEntryPointTests {
    @Test func helpBeforeDispatch() throws {
        // Exercise the resolver directly. Even a future regression must never open a camera from this test.
        var commands: Set<String> = [
            "info", "show", "backup", "extract", "diff", "recipe-check", "recipe-archive",
            "project", "apply-proposal", "mcp", "write-test", "load", "restore", "settings-get",
            "settings-put", "settings-probe", "rename", "check", "map-codes", "ble-scan",
            "ble-check", "ble-backup", "ble-restore", "qualify-guide",
        ]
        for group in [DevelopCLI.commands, ShootCLI.commands, ImportCLI.commands, LiveCLI.commands,
                      BLETrialCLI.commands, SettingsMapCLI.commands, LookCountsCLI.commands,
                      QualifyCLI.commands, RawConvCLI.commands, SetCLI.commands] {
            commands.formUnion(group)
        }
        for command in commands {
            let help = try #require(CLIHelp.resolve(["help", command]))
            #expect(help.status == 0)
            #expect(help.text.contains("fuji " + command))
            #expect(CLI.usage.contains(command))
            for args in [[command, "--help"], [command, "-h"], ["--help", command],
                         [command, "--name", "--help"], ["--timeout", "2", command, "--help"]] {
                #expect(CLIHelp.resolve(args) == help)
            }
        }
        #expect(CLIHelp.resolve(["help", "all"])?.text == CLI.usage)
        #expect(CLIHelp.resolve(["--help-all"])?.text == CLI.usage)
        #expect(CLIHelp.resolve(["recipe-archive", "adapter", "-h"])?.text == RecipeArchiveCommands.usage)
        #expect(CLIHelp.resolve(["help", "qualify-usb"])?.text == QualifyCLI.usage)
        for args in [["help", "unknown"], ["unknown", "-h"], ["show", "--help=wrong"],
                     ["show", "--help-unknown"], ["backup", "-h=1"]] {
            #expect(CLIHelp.resolve(args)?.status == 2)
        }
        for args in [["--version"], ["mcp"], ["show", "help"], ["rename", "--name", "help"],
                     ["recipe-archive", "adapter"], ["load", "recipe.json", "--dry-run"]] {
            #expect(CLIHelp.resolve(args) == nil)
        }
    }

    @Test func extractRecipeIsAnOutputFlag() async throws {
        let photo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".JPG")
        try SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 12:00:00", filmMode: 0x600).write(to: photo)
        defer { try? FileManager.default.removeItem(at: photo) }

        let args = ["extract", photo.path, "--recipe"]
        for form in [args, ["extract", "--recipe", photo.path, "--name", "Test"]] {
            let options = CLI.Options(form)
            #expect(options.parseError == nil)
            #expect(options.flags.contains("--recipe"))
            #expect(options.positional == [photo.path])
        }
        #expect(await CLI.run(args) == 0)
        for command in ["write-test", "qualify-usb", "rawconv", "ble-trial-prepare"] {
            #expect(CLI.Options([command, "--recipe"]).parseError != nil)
            #expect(CLI.Options([command, "--recipe", "look.json"]).values["--recipe"] == "look.json")
        }
    }

    @Test func browserArchivesHaveAnExplicitBoundary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("look.json")
        let model = FakePTPCamera(firmware: "1.32")
        let error = CameraError.invalid(CLIRecipeInput.archiveMessage)
        #expect(CLIRecipeInput.archiveMessage.contains("fuji recipe-archive check"))
        let films: [FilmSimulation] = [.provia, .classicChrome, .acros, .realaAce, .velvia, .astia, .classicNeg]
        for film in films {
            let recipe = Recipe(name: film.rawValue, filmSim: film)
            let archive = try RecipeArchive(recipe: recipe, extras: .init(smoothSkin: .off, dRangePriority: .off,
                                                                          monoWarmCool: 0, monoMagentaGreen: 0))
            let bytes = try archive.encoded()
            try bytes.write(to: file)
            #expect(try RecipeArchive.decode(bytes).downgradeLosses.count == 4)
            #expect(throws: error) { try CLIRecipeInput.fields(file.path) }
            #expect(throws: error) {
                try ProjectInput.compile(path: file.path, inline: nil, target: "slot", model: "X100VI",
                                         firmware: "1.32", existingPath: nil, slot: 7, baseDR: 100)
            }
            let options = CLI.Options(["load", file.path, "--slot", "7", "--backups", folder.path])
            await #expect(throws: error) { try await CLI.load(options, transport: model) }
            #expect(try Data(contentsOf: file) == bytes)
            let original = try RecipeExchange.encode(.recipe(recipe))
            #expect(try CLIRecipeInput.checked(original) == original)
        }
        #expect(await model.writes.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["look.json"])
    }
}
#endif
