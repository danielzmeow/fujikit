import Foundation
import Testing
@testable import Darkroom

@Suite("Photograph review")
struct StudioTests {
    let frames = (1...3).map { Frame(url: URL(fileURLWithPath: "/frame-\($0)"), label: "Frame \($0)", note: "") }

    @MainActor @Test func contactSheetMatchesBundledPhotosAndCredits() throws {
        let directory = (0..<3).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
            .appendingPathComponent("Sample")
        let credits = try String(contentsOf: directory.appendingPathComponent("CREDITS.txt"), encoding: .utf8)
        let manifest = try String(contentsOf: directory.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let filenames = manifest.split(separator: "\n").compactMap { $0.split(separator: " ").last.map(String.init) }
        #expect(SamplePlate.collection.map(\.filename) == filenames)
        for item in SamplePlate.collection {
            #expect(credits.contains(item.caption))
            #expect(credits.contains(item.credit.replacingOccurrences(of: " / ", with: "/")))
            let image = try PrintStyle.thumbnail(directory.appendingPathComponent(item.filename), pixels: 180)
            #expect(image.width > 0 && image.height > 0)
        }
    }

    @Test func navigationFollowsNewOrderAndStopsAtEdges() {
        let urls = frames.map(\.url)
        #expect(ContactSheet.adjacent(to: nil, in: frames, by: 1) == nil)
        #expect(ContactSheet.adjacent(to: urls[0], in: frames, by: -1) == urls[0])
        #expect(ContactSheet.adjacent(to: urls[2], in: frames, by: 1) == urls[2])
        #expect(ContactSheet.adjacent(to: urls[1], in: frames, by: 1) == urls[2])
        #expect(ContactSheet.adjacent(to: urls[1], in: frames.reversed(), by: 1) == urls[0])
    }

    @Test func reorderingNeverDuplicatesAPickOrChangesTheSource() {
        let urls = frames.map(\.url)
        var picks = urls
        ContactSheet.move(urls[0], in: &picks, by: -1)
        ContactSheet.move(urls[2], in: &picks, by: 1)
        #expect(picks == urls)
        ContactSheet.move(urls[0], in: &picks, by: 1)
        #expect(picks == [urls[1], urls[0], urls[2]])
        ContactSheet.toggle(urls[1], in: &picks)
        ContactSheet.move(urls[1], in: &picks, by: 1)
        #expect(picks == [urls[0], urls[2]])
        ContactSheet.toggle(urls[1], in: &picks)
        #expect(picks == [urls[0], urls[2], urls[1]])
        #expect(frames.map(\.url) == urls)
    }
}
