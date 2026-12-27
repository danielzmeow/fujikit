import Foundation
import Testing
@testable import FujiKit

actor SessionGate {
    private var signalled = false
    private var pending: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !signalled { await withCheckedContinuation { pending.append($0) } }
    }

    func signal() {
        signalled = true
        for waiter in pending { waiter.resume() }
        pending.removeAll()
    }
}

private actor SessionUSB: USBTransportWrapper {
    enum Fault { case downloadTimeout, deleteTimeout, deleteDisconnect, deleteClosed, open, disconnect, modeBusy, missingIdentity, sessionClosed, holdList }
    nonisolated let wrapsPhysicalUSB: Bool
    let raw = FakeRawConvCamera()
    var opens = 0
    var closes = 0
    var events: [String] = []
    let fault: Fault?
    let opening: SessionGate?
    let opened = SessionGate()
    let listing = SessionGate()
    let releaseList = SessionGate()

    init(_ fault: Fault? = nil, opening: SessionGate? = nil, physical: Bool = false) {
        self.fault = fault
        self.opening = opening
        wrapsPhysicalUSB = physical
    }

    func mark(_ event: String) { events.append(event) }

    func open(timeout: Duration) async throws {
        opens += 1
        await opened.signal()
        await opening?.wait()
        if fault == .open { throw CameraError.noCamera }
    }

    func close() { closes += 1 }

    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        if op == PTP.Op.getObject, fault == .downloadTimeout { throw CameraError.timeout("download") }
        if op == FujiRawConverter.Op.deleteObject {
            switch fault {
            case .deleteTimeout: throw CameraError.timeout("delete")
            case .deleteDisconnect: throw CameraError.disconnected("delete")
            case .deleteClosed: return PTPResult(code: PTP.Response.sessionNotOpen)
            default: break
            }
        }
        if op == PTP.Op.getObjectHandles, fault == .holdList {
            await listing.signal()
            await releaseList.wait()
        }
        if op == PTP.Op.getDeviceInfo {
            mark("identify")
            if fault == .missingIdentity { return PTPResult(code: PTP.Response.ok, responseMissing: true) }
        }
        if op == PTP.Op.getDevicePropValue {
            if fault == .modeBusy, params == [UInt32(FujiProp.usbMode)] {
                return PTPResult(code: PTP.Response.deviceBusy, data: PTPPack.u16(6))
            }
            if params == [UInt32(FujiProp.tetherCondition)] {
                if fault == .disconnect { throw CameraError.disconnected("unplugged") }
                if fault == .sessionClosed { return PTPResult(code: PTP.Response.sessionNotOpen) }
            }
        }
        return try await raw.transact(op, params: params, dataOut: dataOut, timeout: timeout)
    }
}

@Suite("Shared camera workflows", .timeLimit(.minutes(1)))
struct SharedCameraSessionTests {
    private func queued(_ count: Int, _ session: SharedCameraSession) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await session.queuedCount != count {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    @Test("One connection across complete workflows, including the wait between upload and render")
    func fifo() async throws {
        let base = SessionUSB()
        let session = SharedCameraSession(transport: base, rawTiming: .init(pollInterval: .zero))
        let uploaded = SessionGate(), resume = SessionGate()
        let first = Task {
            try await session.withRAW { converter, info in
                #expect(info.model == "X100VI")
                let load = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
                await base.mark("uploaded")
                await uploaded.signal()
                await resume.wait()
                let result = try await converter.render(profile: load.profile)
                #expect(result.kind == .jpeg)
                await base.mark("rendered")
                await converter.disconnect()
            }
        }
        await uploaded.wait()
        let second = Task {
            try await session.withSlots { link in
                #expect(await link.deviceInfo?.model == "X100VI")
                await base.mark("slots")
                await link.disconnect()
            }
        }
        try await queued(1, session)
        let third = Task { try await session.withRAW { _, _ in await base.mark("raw") } }
        try await queued(2, session)
        #expect(await base.events == ["identify", "uploaded"])
        await resume.signal()
        try await first.value
        try await second.value
        try await third.value
        #expect(await base.events == ["identify", "uploaded", "rendered", "identify", "slots", "identify", "raw"])
        #expect(await base.opens == 1)
        #expect(await base.closes == 0)
        await session.close()
        await session.close()
        #expect(await base.closes == 1)
    }

    @Test("Both public starter fakes support the intended read-only sequence")
    func starter() async throws {
        let session = SharedCameraSession(transport: RehearsalSlotCamera(), slotTiming: .immediate)
        let backup = try await session.withSlots { try await $0.readSlots() }
        #expect(backup.slots.count == 7)
        let model = try await session.withRAW { _, info in info.model }
        #expect(model == "X100VI")
        await session.close()
        let raw = SharedCameraSession(transport: FakeRawConvCamera())
        let name = try await raw.withSlots { await $0.deviceInfo?.model }
        let rawModel = try await raw.withRAW { _, info in info.model }
        #expect(name == rawModel)
        await raw.close()
    }

    @Test("Cancelled waiter never touches the wire, remaining clients keep their order")
    func cancelledWaiter() async throws {
        let resume = SessionGate(), base = SessionUSB(opening: resume)
        let session = SharedCameraSession(transport: base)
        let first = Task { try await session.withSlots { _ in await base.mark("one") } }
        await base.opened.wait()
        let waiter = Task { try await session.withRAW { _, _ in await base.mark("wrong") } }
        try await queued(1, session)
        let last = Task { try await session.withSlots { _ in await base.mark("last") } }
        try await queued(2, session)
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        await resume.signal()
        try await first.value
        try await last.value
        #expect(await base.events == ["identify", "one", "identify", "last"])
        await session.close()
    }

    @Test("A failed or cancelled opener never reconnects queued clients", arguments: [true, false])
    func badOpen(cancel: Bool) async throws {
        let resume = SessionGate(), base = SessionUSB(cancel ? nil : .open, opening: resume)
        let session = SharedCameraSession(transport: base)
        let first = Task { try await session.withSlots { _ in Issue.record("Unexpected slot access") } }
        await base.opened.wait()
        let pending = Task { try await session.withRAW { _, _ in Issue.record("Unexpected RAW access") } }
        try await queued(1, session)
        if cancel { first.cancel() }
        await resume.signal()
        if cancel { await #expect(throws: CancellationError.self) { try await first.value } }
        else { await #expect(throws: CameraError.noCamera) { try await first.value } }
        await #expect(throws: SharedCameraSessionError.closed) { try await pending.value }
        #expect(await base.opens == 1)
        #expect(await base.closes == 1)
        #expect(await base.events.isEmpty)
    }

    @Test("Closing drains the owner but rejects queued clients and all later attempts")
    func explicitClose() async throws {
        let started = SessionGate(), resume = SessionGate(), base = SessionUSB()
        let session = SharedCameraSession(transport: base)
        let first = Task {
            try await session.withSlots { link in
                await started.signal()
                await resume.wait()
                return try await link.fujiCamera.readProp(FujiProp.usbMode)?.intValue
            }
        }
        await started.wait()
        let pending = Task { try await session.withRAW { _, _ in Issue.record("Unexpected entry") } }
        try await queued(1, session)
        let end = Task { await session.close() }
        let other = Task { await session.close() }
        await #expect(throws: SharedCameraSessionError.closed) { try await pending.value }
        #expect(await base.closes == 0)
        await resume.signal()
        #expect(try await first.value == 6)
        await end.value
        await other.value
        #expect(await base.closes == 1)
        await #expect(throws: SharedCameraSessionError.closed) { try await session.withSlots { _ in } }
    }

    @Test("Escaped clients and nested workflows cannot reuse a lease or block closure")
    func nesting() async throws {
        let base = SessionUSB()
        let session = SharedCameraSession(transport: base)
        let escaped = try await session.withRAW { converter, _ in converter }
        await #expect(throws: SharedCameraSessionError.expiredClient) { try await escaped.connect() }
        try await session.withSlots { _ in
            await #expect(throws: SharedCameraSessionError.expiredClient) {
                try await escaped.transport.command(PTP.Op.getDeviceInfo)
            }
            await #expect(throws: SharedCameraSessionError.nestedWorkflow) { try await session.withRAW { _, _ in } }
            await #expect(throws: SharedCameraSessionError.nestedWorkflow) { try await session.handoffToCardReader() }
            await session.close()
        }
        #expect(await base.events == ["identify", "identify"])
        #expect(await base.closes == 1)
    }

    @Test("A changed camera never reaches the next client", arguments: ["model", "firmware"])
    func identity(field: String) async throws {
        let base = SessionUSB()
        let session = SharedCameraSession(transport: base)
        try await session.withSlots { _ in }
        await base.raw.configure { config in
            if field == "model" { config.model = "X-T5" }
            else { config.firmware = "1.32" }
        }
        await #expect(throws: SharedCameraSessionError.identityChanged) {
            try await session.withRAW { _, _ in Issue.record("Wrong camera") }
        }
        #expect(await base.closes == 1)
    }

    @Test("A deferred close from a previous workflow still tears down the idle connection")
    func deferredClose() async throws {
        let base = SessionUSB(), resume = SessionGate()
        let session = SharedCameraSession(transport: base)
        let deferred = try await session.withSlots { _ in
            Task {
                await resume.wait()
                await session.close()
            }
        }
        await resume.signal()
        await deferred.value
        #expect(await base.closes == 1)
    }

    @Test("Busy or missing identity stops slot access. Even an optional RAW probe cannot hide a lost session")
    func badProbe() async {
        for fault in [SessionUSB.Fault.modeBusy, .missingIdentity, .disconnect, .sessionClosed] {
            let base = SessionUSB(fault)
            let session = SharedCameraSession(transport: base)
            await #expect(throws: CameraError.self) {
                if fault == .disconnect || fault == .sessionClosed {
                    try await session.withRAW { _, _ in Issue.record("Unexpected entry") }
                } else {
                    try await session.withSlots { _ in Issue.record("Unexpected entry") }
                }
            }
            await #expect(throws: SharedCameraSessionError.closed) { try await session.withSlots { _ in } }
            #expect(await base.closes == 1)
        }
    }

    @Test("Both SDK wrappers preserve the hardware payload guard before any upload")
    func syntheticGuard() async throws {
        let base = SessionUSB(physical: true)
        let session = SharedCameraSession(transport: base)
        _ = try await session.withRAW { converter, _ in
            await #expect(throws: RawConvError.self) { try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
        }
        await session.close()
        let other = SessionUSB(physical: true)
        let wrapper = SharedPTPTransport(wrapping: other)
        let client = FujiRawConverter(transport: wrapper)
        _ = try await client.connect()
        await #expect(throws: RawConvError.self) { try await client.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
        await wrapper.closeSession()
        for fake in [base, other] {
            #expect(await !fake.raw.ops.contains(FujiRawConverter.Op.sendObjectInfo))
        }
    }

    @Test("Handoff ends sharing exactly once and refuses a second transport owner")
    func handoff() async throws {
        let base = SessionUSB()
        let session = SharedCameraSession(transport: base)
        try await session.withRAW { _, _ in }
        // Test the complete handoff barrier without constructing an ImageCapture browser.
        try await session.prepareCardReader()
        #expect(await base.closes == 1)
        await #expect(throws: SharedCameraSessionError.alreadyHandedOff) { try await session.prepareCardReader() }
        await #expect(throws: SharedCameraSessionError.closed) { try await session.withSlots { _ in } }
        let nested = SharedCameraSession(transport: SharedPTPTransport(wrapping: base))
        await #expect(throws: CameraError.self) { try await nested.withSlots { _ in } }
        await #expect(throws: CameraError.self) { try await nested.prepareCardReader() }
        #expect(await base.opens == 1)
    }

    @Test("Escaping a live command stops pending work and drains before closing")
    func drain() async throws {
        let base = SessionUSB(.holdList)
        let session = SharedCameraSession(transport: base)
        let owner = Task {
            try await session.withRAW { converter, _ in
                Task { _ = try? await converter.transport.command(PTP.Op.getObjectHandles) }
                await base.listing.wait()
            }
        }
        await base.listing.wait()
        await #expect(throws: SharedCameraSessionError.closed) { try await session.withSlots { _ in } }
        #expect(await base.closes == 0)
        await base.releaseList.signal()
        await #expect(throws: SharedCameraSessionError.concurrentCommand) { try await owner.value }
        #expect(await base.closes == 1)
    }

    @Test("Cancellation after an acknowledged operation preserves the result, retires the queue")
    func afterSuccess() async throws {
        let base = SessionUSB()
        let first = SessionGate(), resume = SessionGate()
        let session = SharedCameraSession(transport: base)
        let owner = Task {
            try await session.withRAW { _, info in
                await first.signal()
                await resume.wait()
                return info.model
            }
        }
        await first.wait()
        let next = Task { try await session.withRAW { _, _ in Issue.record("Unexpected access") } }
        try await queued(1, session)
        owner.cancel()
        await resume.signal()
        #expect(try await owner.value == "X100VI")
        await #expect(throws: SharedCameraSessionError.closed) { try await next.value }
        #expect(await base.closes == 1)
    }

    private func waitForWireQueue(_ count: Int, _ transport: SharedPTPTransport) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await transport.queuedWireCount != count {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    @Test("Close drains a late open without reviving it")
    func lateOpen() async throws {
        let resume = SessionGate(), base = SessionUSB(opening: resume)
        let opening = SharedPTPTransport(wrapping: base)
        let opener = Task { try await opening.open(timeout: .seconds(1)) }
        await base.opened.wait()
        let queued = Task { try await opening.open(timeout: .seconds(1)) }
        try await waitForWireQueue(1, opening)
        let close = Task { await opening.closeSession() }
        let disconnected = CameraError.disconnected("shared PTP session closed")
        await #expect(throws: disconnected) { try await queued.value }
        #expect(await base.closes == 0)
        await resume.signal()
        await #expect(throws: disconnected) { try await opener.value }
        await close.value
        #expect(await !opening.isOpen)
        await opening.closeSession()
        #expect(await base.closes == 1)
    }

    @Test("Close rejects queued commands immediately and waits for the active transaction")
    func drainTransaction() async throws {
        let held = SessionUSB(.holdList)
        let shared = SharedPTPTransport(wrapping: held, alreadyOpen: true)
        let command = Task { try await shared.command(PTP.Op.getObjectHandles) }
        await held.listing.wait()
        let queued = Task { try await shared.command(PTP.Op.getDeviceInfo) }
        let queuedOpen = Task { try await shared.open(timeout: .seconds(1)) }
        try await waitForWireQueue(2, shared)
        let close = Task { await shared.closeSession() }
        let disconnected = CameraError.disconnected("shared PTP session closed")
        await #expect(throws: disconnected) { try await queued.value }
        await #expect(throws: disconnected) { try await queuedOpen.value }
        #expect(await !shared.isOpen)
        let secondClose = Task { await shared.closeSession() }
        close.cancel()
        await #expect(throws: disconnected) { try await shared.command(PTP.Op.getDeviceInfo) }
        await #expect(throws: disconnected) { try await shared.open(timeout: .seconds(1)) }
        #expect(await held.closes == 0)
        #expect(await held.events.isEmpty)
        await held.releaseList.signal()
        await #expect(throws: disconnected) { try await command.value }
        await close.value
        await secondClose.value
        #expect(await held.closes == 1)
        #expect(await !shared.isOpen)
        try await shared.open(timeout: .seconds(1))
        #expect(await shared.isOpen)
        await shared.closeSession()
        #expect(await held.closes == 2)
    }

    @Test func downloadFailureStillThrowsAndRetiresSession() async throws {
        let base = SessionUSB(.downloadTimeout)
        let session = SharedCameraSession(transport: base, rawTiming: .init(pollInterval: .zero))
        await #expect(throws: CameraError.timeout("download")) {
            try await session.withRAW { converter, _ in
                let load = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
                _ = try? await converter.render(profile: load.profile) { _ in Issue.record("Unexpected persistence") }
            }
        }
        #expect(await base.closes == 1)
        #expect(await base.raw.deletedHandles.isEmpty)
        await #expect(throws: SharedCameraSessionError.closed) { try await session.withSlots { _ in } }
    }

    @Test("Unconfirmed cleanup preserves the result and retires queued workflows",
          arguments: [nil, SessionUSB.Fault.deleteTimeout, .deleteDisconnect, .deleteClosed])
    private func ambiguousCleanup(fault: SessionUSB.Fault?) async throws {
        let base = SessionUSB(fault), loaded = SessionGate(), resume = SessionGate()
        if fault == nil { await base.raw.configure { $0.refuseOps = [FujiRawConverter.Op.deleteObject] } }
        let session = SharedCameraSession(transport: base, rawTiming: .init(pollInterval: .zero))
        let owner = Task {
            try await session.withRAW { converter, _ in
                let load = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
                await loaded.signal()
                await resume.wait()
                let result = try await converter.render(profile: load.profile) { bytes in
                    #expect(bytes == FakeRawConvCamera.Config().renderBytes)
                }
                #expect(await converter.hadUncertainOutcome)
                await converter.disconnect()
                await #expect(throws: CameraError.self) { try await converter.connect() }
                return result
            }
        }
        await loaded.wait()
        let pending = Task { try await session.withSlots { _ in Issue.record("Unexpected slot access") } }
        try await queued(1, session)
        await resume.signal()
        let result = try await owner.value
        #expect(result.cleanupUnconfirmed)
        #expect(result.data == FakeRawConvCamera.Config().renderBytes)
        await #expect(throws: SharedCameraSessionError.closed) { try await session.withSlots { _ in } }
        await #expect(throws: SharedCameraSessionError.closed) { try await pending.value }
        #expect(await base.closes == 1)
    }
}
