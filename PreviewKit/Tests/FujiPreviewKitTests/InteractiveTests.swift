import Foundation
import XCTest
@testable import FujiPreviewKit

// A one-pixel neutral grayscale JPEG with single-symbol DC and AC tables.
private let jpeg: Data = {
    var data = Data([0xff, 0xd8, 0xff, 0xdb, 0, 67, 0])
    data.append(Data(repeating: 1, count: 64))
    data.append(contentsOf: [0xff, 0xc0, 0, 11, 8, 0, 1, 0, 1, 1, 1, 0x11, 0, 0xff, 0xc4, 0, 38])
    for table: UInt8 in [0, 16] {
        data.append(contentsOf: [table, 1])
        data.append(Data(repeating: 0, count: 16))
    }
    data.append(contentsOf: [0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0, 0x3f, 0xff, 0xd9])
    return data
}()

@MainActor
private final class Probe {
    var events: [PreviewUpdate] = []
    var calls: [String] = []
    var peak = 0
    var active = 0
    var gate: CheckedContinuation<Void, Never>?
    var observedCancellation = false
    weak var session: InteractivePreview?

    func operation(_ label: String, blocking: Bool = false) async -> Data {
        calls.append(label)
        active += 1
        peak = max(peak, active)
        if blocking {
            // Model a transfer that must finish cleanup before it can return.
            await withCheckedContinuation { gate = $0 }
            observedCancellation = Task.isCancelled
        }
        active -= 1
        return jpeg
    }

    func release() {
        gate?.resume()
        gate = nil
    }

    func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("Session did not reach expected state", line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

final class InteractiveTests: XCTestCase {
    private static let catalog = Result { try PreviewCatalog.bundled() }

    private func samples(_ ids: [String]) throws -> [PreviewSample] {
        let image = try CameraRGB(model: "X100VI", width: 1, height: 1, linearRGB: [0.2, 0.6, 0.1])
        return ids.map { PreviewSample(id: $0, image: image, firmware: "1.31") }
    }

    @MainActor
    func testInvalidSamplesAndDelay() async throws {
        let catalog = try Self.catalog.get()
        for ids in [[], [""], ["a", "a"], (0..<9).map(String.init)] {
            XCTAssertThrowsError(try InteractivePreview(catalog: catalog, samples: samples(ids)) { _ in })
        }
        XCTAssertThrowsError(try InteractivePreview(catalog: catalog, samples: samples(["a"]),
                                                     debounce: .milliseconds(-1)) { _ in })
    }

    @MainActor
    func testBurstDiscardsSupersededRefinementAndStaysOffline() async throws {
        let probe = Probe()
        let session = try InteractivePreview(catalog: Self.catalog.get(), samples: samples(["a", "b"]),
                                              debounce: .milliseconds(10)) { probe.events.append($0) }
        let stale = session.submit(.look("provia"))
        XCTAssertTrue(session.refine(stale) { sample in await probe.operation(sample.id) })
        for _ in 0..<200 { session.submit(.look("velvia")) }
        let latest = session.submit(.look("classic-chrome"))
        XCTAssertFalse(session.refine(stale) { _ in jpeg })
        try await probe.wait { probe.events.last?.isLast == true }
        XCTAssertEqual(probe.events.map(\.requestID), [latest, latest])
        XCTAssertEqual(probe.events.map(\.sampleID), ["a", "b"])
        XCTAssertEqual(probe.events.map(\.isLast), [false, true])
        XCTAssertTrue(probe.calls.isEmpty)
        for event in probe.events {
            guard case .approximation = event.result else { return XCTFail("Unexpected connected result") }
        }
    }

    @MainActor
    func testOlderNoncooperativeOperationSerializesNewRefinementsButNotPreviews() async throws {
        let probe = Probe()
        defer { probe.release() }
        let session = try InteractivePreview(catalog: Self.catalog.get(), samples: samples(["a", "b"]),
                                              debounce: .zero) { probe.events.append($0) }
        let first = session.submit(.look("provia"))
        XCTAssertTrue(session.refine(first) { sample in await probe.operation("old-" + sample.id, blocking: true) })
        XCTAssertFalse(session.refine(first) { _ in jpeg })
        try await probe.wait { probe.gate != nil }
        XCTAssertEqual(probe.events.map(\.requestID), [first, first])
        let middle = session.submit(.look("velvia"))
        XCTAssertTrue(session.refine(middle) { _ in await probe.operation("middle") })
        try await probe.wait { probe.events.count >= 4 }
        let last = session.submit(.look("reala-ace"))
        XCTAssertTrue(session.refine(last) { sample in await probe.operation("new-" + sample.id) })
        try await probe.wait { probe.events.count >= 6 }
        XCTAssertEqual(probe.calls, ["old-a"])
        probe.release()
        try await probe.wait { probe.events.count >= 8 }
        XCTAssertTrue(probe.observedCancellation)
        XCTAssertEqual(probe.peak, 1)
        XCTAssertEqual(probe.calls, ["old-a", "new-a", "new-b"])
        XCTAssertEqual(probe.events.map(\.requestID), [first, first, middle, middle, last, last, last, last])
        XCTAssertEqual(probe.events.suffix(2).map(\.isLast), [false, true])
        for event in probe.events.suffix(2) {
            guard case .refinement(let bytes) = event.result else { return XCTFail("Missing refinement") }
            XCTAssertEqual(bytes, jpeg)
        }
        XCTAssertFalse(session.refine(last) { _ in jpeg })
    }

    @MainActor
    func testReentrantSubmissionAndCancellationInCallback() async throws {
        let probe = Probe()
        let session = try InteractivePreview(catalog: Self.catalog.get(), samples: samples(["a", "b"]),
                                              debounce: .zero) { event in
            probe.events.append(event)
            if probe.events.count == 1 {
                probe.session?.submit(.look("provia"))
            } else {
                probe.session?.cancel()
            }
        }
        probe.session = session
        let first = session.submit(.look("velvia"))
        session.refine(first) { _ in await probe.operation("refinement") }
        try await probe.wait { probe.events.count >= 2 }
        XCTAssertNil(session.currentID)
        XCTAssertEqual(probe.events.map(\.sampleID), ["a", "a"])
        XCTAssertNotEqual(probe.events[0].requestID, probe.events[1].requestID)
        XCTAssertTrue(probe.calls.isEmpty)
    }

    @MainActor
    func testFailuresAreTerminalAndRedacted() async throws {
        let probe = Probe()
        let session = try InteractivePreview(catalog: Self.catalog.get(), samples: samples(["a", "b"]),
                                              debounce: .zero) { probe.events.append($0) }
        let failed = session.submit(.look("unsupported"))
        session.refine(failed) { _ in await probe.operation("must not run") }
        try await probe.wait { probe.events.last?.isLast == true }
        guard case .failure(.approximation, .preview(.unknownLook)) = probe.events.last?.result else {
            return XCTFail("Missing offline error")
        }
        XCTAssertTrue(probe.calls.isEmpty)
        XCTAssertFalse(session.refine(failed) { _ in jpeg })
        for expected in [PreviewSessionError.refinementFailed, .invalidJPEG] {
            let id = session.submit(.look("astia"))
            session.refine(id) { _ in
                if expected == .refinementFailed { throw NSError(domain: "private-string", code: 1) }
                return jpeg.dropLast()
            }
            try await probe.wait {
                if case .failure(.refinement, _) = probe.events.last?.result { return probe.events.last?.requestID == id }
                return false
            }
            guard let event = probe.events.last, case .failure(.refinement, let error) = event.result else {
                return XCTFail("Missing client error")
            }
            XCTAssertEqual(error, expected)
            XCTAssertFalse(error.description.contains("private-string"))
            XCTAssertEqual(event.sampleID, "a")
            XCTAssertTrue(event.isLast)
        }
    }

    @MainActor
    func testCancellationAndDeinitInvalidateInFlightCallback() async throws {
        let probe = Probe()
        defer { probe.release() }
        var session: InteractivePreview? = try InteractivePreview(
            catalog: Self.catalog.get(), samples: samples(["a"]), debounce: .zero
        ) { probe.events.append($0) }
        probe.session = session
        let id = try XCTUnwrap(session?.submit(.look("provia")))
        session?.refine(id) { _ in await probe.operation("cancel", blocking: true) }
        try await probe.wait { probe.gate != nil }
        session?.cancel()
        XCTAssertNil(session?.currentID)
        session = nil
        XCTAssertNil(probe.session)
        probe.release()
        try await probe.wait { probe.active == 0 }
        XCTAssertTrue(probe.observedCancellation)
        XCTAssertEqual(probe.events.count, 1)
    }

    func testJPEGRequiresValidStructureAndWholeScan() {
        XCTAssertTrue(RefinementJPEG.accepts(jpeg))
        XCTAssertTrue(RefinementJPEG.accepts((Data([0]) + jpeg).dropFirst()))
        for i in 0..<jpeg.count { XCTAssertFalse(RefinementJPEG.accepts(jpeg.prefix(i))) }
        for invalid in [Data([255,216,255,217]), jpeg + jpeg, jpeg.dropLast(3) + Data([255,217])] {
            XCTAssertFalse(RefinementJPEG.accepts(invalid))
        }
        for (index, byte) in [(4, UInt8.max), (5, 1), (77, 0), (79, 0), (80, 4)] {
            var damaged = jpeg
            damaged[index] = byte
            XCTAssertFalse(RefinementJPEG.accepts(damaged))
        }
    }
}
