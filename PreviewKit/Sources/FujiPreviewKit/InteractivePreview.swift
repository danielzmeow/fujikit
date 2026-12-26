import Foundation

/// Keep original RAFs in the client. Use a stable, nonidentifying ID to map
/// each decoded sample back to its source when refinement is explicitly requested.
public struct PreviewSample: Identifiable, Sendable {
    public let id: String
    public let image: CameraRGB
    public let firmware: String

    public init(id: String, image: CameraRGB, firmware: String) {
        self.id = id
        self.image = image
        self.firmware = firmware
    }
}

public enum PreviewEdit: Sendable {
    case look(String)
    case correction(FrozenCorrection)
}

public enum PreviewStage: Sendable, Equatable {
    case approximation, refinement
}

public enum PreviewSessionError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidSamples, invalidDebounce
    case preview(PreviewError)
    case renderingFailed, refinementFailed, invalidJPEG

    public var description: String {
        switch self {
        case .invalidSamples:
            "Use 1–8 unique sample IDs, exact firmware versions and at most 12 million pixels in total."
        case .invalidDebounce: "Choose a preview delay from zero to 60 seconds."
        case .preview(let error): error.description
        case .renderingFailed: "Could not compute the offline approximation."
        case .refinementFailed: "The client refinement failed. Check the session before trying again."
        case .invalidJPEG: "The client returned an incomplete or unsupported JPEG."
        }
    }
}

public enum PreviewResult: Sendable {
    case approximation(PreviewImage)
    /// A JPEG supplied by the client's explicit refinement callback.
    case refinement(Data)
    case failure(PreviewStage, PreviewSessionError)
}

public struct PreviewUpdate: Sendable {
    public let requestID: UUID
    public let sampleID: String
    public let result: PreviewResult
    /// Final sample of this stage, or its first error. Superseded requests
    /// and explicit cancellation stop delivery without a terminal update.
    public let isLast: Bool
}

/// One editor and one client refinement channel. All control and delivery is
/// serialized on the main actor. Workers run outside it, one per stage at most.
@MainActor
public final class InteractivePreview {
    public typealias Refinement = @Sendable (PreviewSample) async throws -> Data

    private enum Phase { case waiting, rendering, ready, failed }
    private struct Request {
        let id: UUID
        let edit: PreviewEdit
        let due: ContinuousClock.Instant
        var phase = Phase.waiting
        var requested = false
        var pending: Refinement?
    }

    private let catalog: PreviewCatalog
    private let samples: [PreviewSample]
    private let debounce: Duration
    private let onUpdate: @MainActor @Sendable (PreviewUpdate) -> Void
    private var current: Request?
    private var offline: Task<Void, Never>?
    private var connected: Task<Void, Never>?

    public var currentID: UUID? { current?.id }

    public init(catalog: PreviewCatalog, samples: [PreviewSample],
                debounce: Duration = .milliseconds(60),
                onUpdate: @escaping @MainActor @Sendable (PreviewUpdate) -> Void) throws {
        guard (1...8).contains(samples.count), Set(samples.map(\.id)).count == samples.count,
              samples.allSatisfy({ !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.firmware.wholeMatch(of: /[0-9]+\.[0-9]+/) != nil }),
              samples.reduce(0, { $0 + $1.image.linearRGB.count }) <= 36_000_000
        else { throw PreviewSessionError.invalidSamples }
        guard (.zero ... .seconds(60)).contains(debounce) else { throw PreviewSessionError.invalidDebounce }
        self.catalog = catalog
        self.samples = samples
        self.debounce = debounce
        self.onUpdate = onUpdate
    }

    deinit {
        offline?.cancel()
        connected?.cancel()
    }

    /// Replace the pending edit and cancel both workers. Never calls a client
    /// refinement unless refine(_:using:) is separately requested for this ID.
    @discardableResult
    public func submit(_ edit: PreviewEdit) -> UUID {
        cancel()
        let id = UUID()
        current = Request(id: id, edit: edit, due: .now.advanced(by: debounce))
        startOffline()
        return id
    }

    /// Accept once per current request. Wait for successful local previews and
    /// any older callback to finish. The client must await all device work and
    /// cleanup before returning, even on cancellation. No retries are performed.
    @discardableResult
    public func refine(_ id: UUID, using operation: @escaping Refinement) -> Bool {
        guard current?.id == id, current?.requested == false, current?.phase != .failed else { return false }
        current?.requested = true
        current?.pending = operation
        startRefinement()
        return true
    }

    /// Immediately invalidate delivery. Cancellation of in-flight client work
    /// is cooperative, so retain this session across edits on the same device.
    public func cancel() {
        current = nil
        offline?.cancel()
        connected?.cancel()
    }

    private func startOffline() {
        guard offline == nil, let request = current, request.phase == .waiting else { return }
        current?.phase = .rendering
        let id = request.id, due = request.due, edit = request.edit
        offline = Task.detached(priority: .userInitiated) { [weak self, catalog, samples] in
            try? await Task.sleep(until: due, clock: .continuous)
            for (index, sample) in samples.enumerated() {
                guard !Task.isCancelled else { break }
                let result: PreviewResult
                do {
                    let image: PreviewImage
                    switch edit {
                    case .look(let name):
                        image = try catalog.render(sample.image, using: name)
                    case .correction(let profile):
                        image = try catalog.render(sample.image, correction: profile, firmware: sample.firmware)
                    }
                    result = .approximation(image)
                } catch let error as PreviewError {
                    result = .failure(.approximation, .preview(error))
                } catch {
                    result = .failure(.approximation, .renderingFailed)
                }
                guard await self?.deliver(id, sample.id, result, index == samples.count - 1) == true else { break }
            }
            await self?.offlineEnded()
        }
    }

    private func offlineEnded() {
        offline = nil
        startOffline()
        startRefinement()
    }

    private func startRefinement() {
        guard connected == nil, offline == nil, current?.phase == .ready,
              let id = current?.id, let operation = current?.pending else { return }
        current?.pending = nil
        connected = Task.detached(priority: .userInitiated) { [weak self, samples] in
            for (index, sample) in samples.enumerated() {
                guard !Task.isCancelled else { break }
                let result: PreviewResult
                do {
                    let jpeg = try await operation(sample)
                    guard !Task.isCancelled else { break }
                    result = RefinementJPEG.accepts(jpeg) ? .refinement(jpeg) : .failure(.refinement, .invalidJPEG)
                } catch {
                    // Never forward client errors which may reveal paths, names or serial numbers.
                    result = .failure(.refinement, .refinementFailed)
                }
                guard await self?.deliver(id, sample.id, result, index == samples.count - 1) == true else { break }
            }
            await self?.refinementEnded()
        }
    }

    private func refinementEnded() {
        connected = nil
        startRefinement()
    }

    private func deliver(_ id: UUID, _ sample: String, _ result: PreviewResult, _ last: Bool) -> Bool {
        guard current?.id == id, !Task.isCancelled else { return false }
        let terminal: Bool
        if case .failure = result {
            current?.phase = .failed
            current?.pending = nil
            terminal = true
        } else {
            if last, case .approximation = result { current?.phase = .ready }
            terminal = last
        }
        onUpdate(PreviewUpdate(requestID: id, sampleID: sample, result: result, isLast: terminal))
        // The callback may synchronously cancel, submit or request refinement.
        return !terminal && current?.id == id
    }
}
