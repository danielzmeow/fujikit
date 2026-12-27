import Foundation
import Testing
@testable import FujiKit
#if os(macOS)
@testable import fuji
#endif

@Suite("Import file and metadata integrity")
struct ImportIntegrityTests {
    private let day = "2026-10-09"

    @Test func dryRunDoesNotAdoptFilesOrRewriteManifests() async throws {
        let root = try TempDir.make("plan")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let bytes = SyntheticJPEG.make(dateTimeOriginal: exifDate(day))
        let item = ImportItem(id: "1", name: "DSCF2000.JPG", size: bytes.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(items: [item], bodies: ["1": bytes])
        let dir = library.folder(for: day)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try bytes.write(to: dir.appendingPathComponent(item.name))
        let plan = try await PhotoImporter.run(source: source, library: library, options: .init(since: day, dryRun: true))
        #expect(plan.plan.already == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == [item.name])
        #expect(!FileManager.default.fileExists(atPath: library.incoming.path))
    }

    @Test func exifDayChangeHonorsReimport() async throws {
        let root = try TempDir.make("again")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let bytes = SyntheticJPEG.make(dateTimeOriginal: exifDate(day))
        let item = ImportItem(id: "2", name: "DSCF2000.JPG", size: bytes.count)
        let source = ScriptedSource(items: [item], bodies: ["2": bytes])
        for name in ["DSCF2000.JPG", "DSCF2000_2.JPG"] {
            let result = try await PhotoImporter.importItems([item], from: source, into: library, options: .init(reimport: true))
            #expect(result.saved.map(\.file) == [name])
            #expect(try Data(contentsOf: library.folder(for: day).appendingPathComponent(name)) == bytes)
        }
    }

    @Test func invalidDateAndOversizedOffsetCannotRedirectImports() {
        #expect(ImportDay.parse("2024-02-29") == "2024-02-29")
        #expect(ImportDay.parse("2100-02-29") == nil)
        #expect(ImportDay.parse("2024--2-1") == nil)
        #expect(CaptureTime.parsePTP("20260431T120000") == nil)
        #expect(CaptureTime.parsePTP("20260430T120000+0890") == nil)
        #expect(CaptureTime.parseEXIF(exifDate(day), offset: "+\(Int.max):00")?.utcOffset == nil)
        #expect(CaptureTime.parseEXIF(exifDate(day), offset: "-04:00")?.utcOffset == -14400)
    }

    @Test func chooseKnownCaptureOverUndatedAndRejectNegativeLimit() async throws {
        let root = try TempDir.make("limits")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: exifDate(day))
        let items = [ImportItem(id: "2", name: "Z.JPG"), ImportItem(id: "1", name: "A.JPG", captured: CaptureTime.parsePTP(ptpDate(day)))]
        let source = ScriptedSource(items: items, bodies: ["1": jpeg, "2": jpeg])
        await #expect(throws: ImportError.self) {
            try await PhotoImporter.importItems(items, from: source, into: library, options: .init(limit: -1))
        }
        let result = try await PhotoImporter.run(source: source, library: library, options: .init(since: nil, includeUndated: true, last: 1))
        #expect(result.saved.map(\.file) == ["A.JPG"])
    }

    @Test func dayAndManifestStayBoundToLibrary() async throws {
        let root = try TempDir.make("names")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let library = ImportLibrary(root: root)
        for name in ["../photo.jpg", "sub/photo.raf", "manifest.json", "", "photo\0.jpg"] {
            await #expect(throws: ImportError.self) {
                try await library.stagingURL(for: ImportItem(id: "x", name: name))
            }
        }
        let a = try await library.stagingURL(for: .init(id: "a/b", name: "same.JPG"))
        let b = try await library.stagingURL(for: .init(id: "a_b", name: "same.JPG"))
        #expect(a != b)
        let long = try await library.stagingURL(for: .init(id: String(repeating: "long-path/", count: 50), name: "a.JPG"))
        #expect(long.lastPathComponent.utf8.count < 255)
        let dir = library.folder(for: day)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = ImportManifest(day: "2026-10-10")
        try JSONEncoder().encode(manifest).write(to: library.manifestURL(for: day))
        await #expect(throws: ImportError.self) { try await library.manifest(for: day) }
        try fm.createSymbolicLink(at: library.folder(for: "2026-10-11"), withDestinationURL: dir)
        await #expect(throws: ImportError.self) { try await library.manifest(for: "2026-10-11") }
    }

    @Test func ignoreUnrelatedOrConflictingCompanionDates() async throws {
        let dir = try TempDir.make("companions")
        defer { try? FileManager.default.removeItem(at: dir) }
        let items: [ImportItem] = [
            .init(id: "1", name: "A.JPG", captured: CaptureTime.parsePTP(ptpDate(day))),
            .init(id: "2", name: "A.JPG", captured: CaptureTime.parsePTP(ptpDate("2026-10-10"))),
            .init(id: "3", name: "A.RAF"),
            .init(id: "4", name: "B.MOV", captured: CaptureTime.parsePTP(ptpDate(day))),
            .init(id: "5", name: "B.RAF"),
            .init(id: "6", name: "C.JPG", captured: CaptureTime.parsePTP(ptpDate(day))),
            .init(id: "7", name: "C.RAF"),
            .init(id: "8", name: "C.MOV")
        ]
        let plan = try await PhotoImporter.run(source: ScriptedSource(items: items, bodies: [:]),
            library: ImportLibrary(root: dir), options: .init(since: day, includeMovies: true, dryRun: true))
        #expect(plan.plan.undated == 3)
        #expect(plan.plan.inRange == 5)
    }

    @Test func staleTransfersAreNeverErased() async throws {
        let dir = try TempDir.make("stale")
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = ImportLibrary(root: dir)
        let item = ImportItem(id: "1", name: "A.RAF")
        let old = try await library.stagingURL(for: item)
        try Data([9]).write(to: old)
        #expect(throws: ImportError.self) { try PartialFile(destination: old, expected: 20) }
        let next = try await library.stagingURL(for: item)
        #expect(next != old)
        #expect(try Data(contentsOf: old) == Data([9]))
        let temp = try PartialFile(destination: next, expected: 20)
        try FileManager.default.removeItem(at: temp.partURL)
        try Data([8]).write(to: temp.partURL)
        #expect(throws: ImportError.self) { try temp.finish() }
        temp.discard()
        #expect(try Data(contentsOf: temp.partURL) == Data([8]))
    }

    @Test func partialMustBeAnExclusiveFile() throws {
        let dir = try TempDir.make("partial")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let target = dir.appendingPathComponent("item")
        let part = target.appendingPathExtension("part")
        let saved = dir.appendingPathComponent("saved")
        let original = Data(repeating: 42, count: 655)
        try original.write(to: saved)
        try fm.createSymbolicLink(at: part, withDestinationURL: saved)
        #expect(throws: ImportError.self) { try PartialFile(destination: target, expected: 512) }
        try fm.removeItem(at: part)
        try fm.linkItem(at: saved, to: part)
        #expect(throws: ImportError.self) { try PartialFile(destination: target, expected: 512) }
        #expect(try Data(contentsOf: saved) == original)
        try fm.removeItem(at: part)
        let first = try PartialFile(destination: target, expected: 512)
        defer { first.close() }
        #expect(throws: ImportError.self) { try PartialFile(destination: target, expected: 512) }
    }

    #if os(macOS)
    @Test @MainActor func invalidCLIOptionsRejectedBeforeConnecting() throws {
        for args in [["--port", "65536"], ["--function", "-1"], ["--limit", "-1"], ["--limit", "many"],
                     ["--client-state", "-3"], ["--catalog", "-1"], ["--all", "--since", day],
                     ["--thumbs-only", "--no-thumbs"], ["--dryrun"]] {
            #expect(throws: ImportError.self) { try ImportCLI.Args(["import-wifi"] + args).validate() }
        }
        try ImportCLI.Args(["import-wifi", "--port", "55740", "--last", "3", "--dry-run"]).validate()
    }
    #endif
}
