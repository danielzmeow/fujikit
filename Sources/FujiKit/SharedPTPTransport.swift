// FIFO-serialized wrapper around one `PTPTransport` session so multiple FujiKit clients (for example `CameraLink` and
// `FujiRawConverter`) can share a single USB RAW CONV./BACKUP RESTORE session without opening duplicate sessions or
// tearing down each other's link on disconnect.
import Foundation

public actor SharedPTPTransport: PTPTransport {
    private let base: any PTPTransport
    private let ownsBaseClose: Bool
    public private(set) var isOpen: Bool
    private var generation: UInt64 = 0
    private var closing = false
    private var needsClose: Bool
    private var wireBusy = false
    private var drainWaiter: CheckedContinuation<Void, Never>?
    private var closeWaiters: [CheckedContinuation<Void, Never>] = []
    private var wireWaiters: [(id: UUID, cont: CheckedContinuation<Void, any Error>)] = []
    var queuedWireCount: Int { wireWaiters.count }

    /// - Parameters:
    ///   - base: The underlying `PTPTransport` (e.g., `ImageCaptureTransport`).
    ///   - alreadyOpen: Set `true` if `base.open(timeout:)` was already completed before wrapping.
    ///   - ownsBaseClose: When `true` (default), `closeSession()` closes `base`. Set `false` if the caller manages
    ///     `base.close()` itself.
    public init(wrapping base: any PTPTransport, alreadyOpen: Bool = false, ownsBaseClose: Bool = true) {
        self.base = base
        self.isOpen = alreadyOpen
        self.needsClose = alreadyOpen
        self.ownsBaseClose = ownsBaseClose
    }

    /// Idempotent open: opens `base` once and reuses the open session for subsequent clients.
    public func open(timeout: Duration) async throws {
        let token = generation
        try validate(token)
        try await acquireWire()
        defer { releaseWire() }
        try Task.checkCancellation()
        try validate(token)
        guard !isOpen else { return }
        needsClose = true
        do {
            try await base.open(timeout: timeout)
            try validate(token)
            isOpen = true
        } catch {
            if token == generation { invalidate() }
            throw error
        }
    }

    /// Safe no-op for individual client `disconnect()` calls (`CameraLink.disconnect()`, `FujiRawConverter.disconnect()`).
    /// Call `closeSession()` explicitly when tearing down the shared USB session.
    public func close() async {}

    /// Explicitly tear down the shared session, fail any queued waiters, and close `base` if `ownsBaseClose` is true.
    public func closeSession() async {
        if closing {
            await withCheckedContinuation { closeWaiters.append($0) }
            return
        }
        closing = true
        invalidate()
        // No new owner can acquire the wire while closing. Even a cancelled
        // closer must wait for the current owner's defer before touching base.
        if wireBusy {
            await withCheckedContinuation { drainWaiter = $0 }
        }
        if ownsBaseClose && needsClose { await base.close() }
        needsClose = false
        closing = false
        for waiter in closeWaiters { waiter.resume() }
        closeWaiters.removeAll()
    }

    private func invalidate() {
        generation &+= 1
        isOpen = false
        failAllWaiters(CameraError.disconnected("shared PTP session closed"))
    }

    private func validate(_ token: UInt64) throws {
        guard token == generation, !closing else { throw CameraError.disconnected("shared PTP session closed") }
    }

    public func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        let token = generation
        try validate(token)
        try await acquireWire()
        defer { releaseWire() }
        try Task.checkCancellation()
        try validate(token)
        guard isOpen else { throw CameraError.disconnected("shared PTP session is not open") }
        do {
            let result = try await base.transact(operation, params: params, dataOut: dataOut, timeout: timeout)
            try validate(token)
            if result.code == PTP.Response.sessionNotOpen { invalidate() }
            return result
        } catch {
            // Unknown errors may represent a lost response. Never silently
            // reopen a queued command on a different session.
            if token == generation { invalidate() }
            throw error
        }
    }

    private func acquireWire() async throws {
        try Task.checkCancellation()
        if !wireBusy {
            wireBusy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                wireWaiters.append((id, cont))
            }
        } onCancel: {
            Task { await self.cancelWireWaiter(id) }
        }
    }

    private func cancelWireWaiter(_ id: UUID) {
        if let idx = wireWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = wireWaiters.remove(at: idx)
            waiter.cont.resume(throwing: CancellationError())
        }
    }

    private func releaseWire() {
        if !wireWaiters.isEmpty {
            let next = wireWaiters.removeFirst()
            next.cont.resume()
            return
        }
        wireBusy = false
        drainWaiter?.resume()
        drainWaiter = nil
    }

    private func failAllWaiters(_ error: any Error) {
        let pending = wireWaiters
        wireWaiters.removeAll()
        for waiter in pending {
            waiter.cont.resume(throwing: error)
        }
    }
}

extension SharedPTPTransport: USBTransportWrapper {
    nonisolated var wrapsPhysicalUSB: Bool { base.requiresRAFPayload }
}
