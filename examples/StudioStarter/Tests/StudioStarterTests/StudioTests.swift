import FujiKit
import FujiPreviewKit
import XCTest
@testable import StudioStarter

final class StudioTests: XCTestCase {
    @MainActor
    func testThreeMatchingUploadsAndOneWinningLook() async throws {
        let camera = FakeRawConvCamera()
        let receipt = try await Demo.run(camera: camera)
        let expected = try Demo.photos()
        XCTAssertEqual(receipt.approximations, expected.map(\.sample.id))
        XCTAssertEqual(receipt.refinements, receipt.approximations)
        XCTAssertEqual(receipt.selection.lookID, "classic-chrome")
        let commands = await camera.commands
        let uploads = commands.filter { $0.op == FujiRawConverter.Op.sendObject2 }.compactMap(\.dataOut)
        XCTAssertEqual(uploads, expected.map(\.raf))
        XCTAssertEqual(Set(uploads).count, 3)
        let writes = commands.filter { $0.op == PTP.Op.setDevicePropValue }.map(\.params)
        let pair = [[UInt32(FujiRawConverter.Prop.profile)], [UInt32(FujiRawConverter.Prop.startConversion)]]
        XCTAssertEqual(writes, pair + pair + pair, "Slot owner must remain read-only")
        let profiles = await camera.renderedProfiles
        XCTAssertEqual(profiles.count, 3)
        for bytes in profiles {
            let profile = try D185Profile(bytes)
            XCTAssertEqual(Int(profile[D185Layout.full.filmSimulation]), FilmSimulation.classicChrome.code)
            XCTAssertEqual(profile[D185Layout.full.shadow], 10)
        }
        let deleted = await camera.deletedHandles
        XCTAssertEqual(Set(deleted).count, 3)
        let closed = await camera.closed
        XCTAssertTrue(closed)
    }

    func testAllSimulationIDsResolveAndUnmodeledSettingsStayVisible() throws {
        let ids = try FilmSimulation.allCases.map { try Demo.selection($0).lookID }
        XCTAssertEqual(Set(ids), Set(try PreviewCatalog.bundled().looks.map(\.id)))
        let selection = try Demo.selection(.classicChrome)
        for name in ["grain", "white_balance", "color_chrome", "shadow", "noise_reduction"] {
            XCTAssertTrue(selection.unmodeled.contains(name))
        }
    }

    @MainActor
    func testStaleSelectionAndExplicitExtraNeverReachConnection() async throws {
        let camera = FakeRawConvCamera()
        let studio = try Studio(catalog: .bundled(), photos: Demo.photos(), camera: camera) { _ in }
        let stale = studio.select(try Demo.selection(.velvia))
        let archive = try RecipeArchive(recipe: Recipe(name: "Test", filmSim: .provia),
                                        extras: .init(smoothSkin: .off))
        let extended = Selection(archive: archive)
        XCTAssertTrue(extended.unmodeled.contains("extras.smooth_skin"))
        let active = studio.select(extended)
        XCTAssertFalse(try studio.refine(stale))
        XCTAssertThrowsError(try studio.refine(active))
        await studio.close()
        let opened = await camera.opened
        XCTAssertFalse(opened)
    }

    func testUnappliedFieldsBlockConversion() throws {
        let dormant = try RecipeArchive(recipe: Recipe(name: "Test", filmSim: .provia, kelvin: 5600))
        XCTAssertThrowsError(try Selection(archive: dormant).settings()) {
            XCTAssertEqual($0 as? StudioError, .unappliedSettings(["kelvin"]))
        }
        var base = try D185Profile(FakeRawConvCamera.sampleProfile())
        base[D185Layout.full.dynamicRange] = 100
        let settings = RenderSettings(recipe: Recipe(name: "Test", filmSim: .provia, dynamicRange: .dr400))
        XCTAssertThrowsError(try Selection.checkedProfile(settings, base: base)) {
            XCTAssertEqual($0 as? StudioError, .unappliedSettings(["dynamic_range"]))
        }
        let mono = try Demo.selection(.acrosR).settings()
        XCTAssertThrowsError(try Selection.checkedProfile(mono, base: base))
    }

    @MainActor
    func testRefusalOrUnconfirmedCleanupStopsBeforeAnotherSample() async throws {
        for fault in ["firmware", "priority", "truncated", "delete"] {
            var config = FakeRawConvCamera.Config()
            switch fault {
            case "firmware": config.firmware = "1.31"
            case "priority":
                var profile = try D185Profile(config.profile)
                profile[D185Layout.full.dRangePriority] = 1
                config.profile = profile.bytes
            case "truncated": config.renderBytes.removeLast()
            default: config.refuseOps = [FujiRawConverter.Op.deleteObject]
            }
            let camera = FakeRawConvCamera(config: config)
            do {
                _ = try await Demo.run(camera: camera)
                XCTFail("Unexpected success during \(fault)")
            } catch {
                XCTAssertEqual(error as? StudioError, .failed(.refinement, .refinementFailed))
            }
            let ops = await camera.ops
            XCTAssertEqual(ops.filter { $0 == FujiRawConverter.Op.sendObject2 }.count, fault == "firmware" ? 0 : 1)
            let profiles = await camera.renderedProfiles
            XCTAssertEqual(profiles.count, ["firmware", "priority"].contains(fault) ? 0 : 1)
            let deleted = await camera.deletedHandles
            XCTAssertEqual(deleted, [])
            let closed = await camera.closed
            XCTAssertTrue(closed)
        }
    }
}
