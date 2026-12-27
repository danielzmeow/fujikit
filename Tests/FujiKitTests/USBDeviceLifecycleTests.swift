import Foundation
import Testing
@testable import FujiKit

@Suite("USB callback ordering", .timeLimit(.minutes(1)))
@MainActor
struct USBDeviceLifecycleTests {
    private final class Device {
        let identity: USBDeviceIdentity
        init(_ location: Int32 = 0, _ serial: String? = nil) {
            identity = USBDeviceIdentity(location: location, serial: serial)
        }
    }
    private typealias Devices = USBDeviceLifecycle<Device>
    private typealias Reply = @Sendable (Result<Int, CameraError>) -> Void

    @Test("Cancellation settles a pending request immediately, ignoring late replies")
    func cancelRequest() async throws {
        let list = Devices()
        let replies = AsyncStream.makeStream(of: Reply.self)
        var iterator = replies.stream.makeAsyncIterator()
        let request = Task { @MainActor in
            do {
                _ = try await list.request(timeout: .seconds(30), description: "cancel") { (reply: @escaping Reply) in
                    replies.continuation.yield(reply)
                }
                Issue.record("Cancelled request returned a value")
            } catch is CancellationError {}
            // Measure at the throw, before the test runner schedules the awaiting test.
            return ContinuousClock.now
        }
        let late = try #require(await iterator.next())
        #expect(list.requestPending)
        let start = ContinuousClock.now
        request.cancel()
        let elapsed = try await request.value - start
        #expect(elapsed < .milliseconds(200))
        #expect(!list.requestPending)
        let next: Int = try await list.request(timeout: .seconds(1), description: "next") { reply in
            late(.success(-1))
            late(.failure(.timeout("old")))
            reply(.success(42))
        }
        #expect(next == 42)
        #expect(!list.requestPending)
    }

    @Test("Cancellation before installation never starts an ImageCaptureCore request")
    func alreadyCancelled() async {
        let list = Devices()
        let request = Task { @MainActor in
            try await list.request(timeout: .seconds(30), description: "cancel") { (reply: @escaping Reply) in
                Issue.record("Pre-cancelled request started")
                reply(.success(0))
            }
        }
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(!list.requestPending)
    }

    @Test("Either a nonzero port or a nonempty serial can identify a mode switch")
    func modeSwitch() async throws {
        for (old, replacement) in [(Device(12), Device(12)), (Device(0, "A"), Device(20, "A"))] {
            let list = Devices()
            #expect(list.add(old))
            let started = SessionGate()
            let request = Task { @MainActor in
                try await list.request(timeout: .seconds(30), description: "old") { (_: Reply) in
                    Task { await started.signal() }
                }
            }
            await started.wait()
            let generation = list.generation
            #expect(list.add(replacement, sessionActive: true, identity: { $0.identity }))
            #expect(list.selected === replacement)
            #expect(!list.requestPending)
            await #expect(throws: CameraError.disconnected("the USB session ended during a request")) {
                try await request.value
            }
            #expect(throws: CameraError.self) { try list.check(old, generation) }
            let current = list.generation
            #expect(!list.remove(old))
            try list.check(replacement, current)
        }
    }

    @Test func delegateEventsAreFIFO() async {
        let events = AsyncStream.makeStream(of: Int.self)
        for i in 0..<64 {
            ImageCaptureTransport.enqueueDelegateEvent { events.continuation.yield(i) }
        }
        ImageCaptureTransport.enqueueDelegateEvent { events.continuation.finish() }
        var observed: [Int] = []
        for await i in events.stream { observed.append(i) }
        #expect(observed == Array(0..<64))
    }

    @Test func replacementRetiresOnlyOldDeviceOnce() {
        let list = Devices(), old = Device(1), next = Device(2)
        var retired: [Device] = []
        #expect(list.add(old))
        let changed = list.add(next, sessionActive: false, identity: { $0.identity }) { replaced in
            #expect(list.selected === replaced)
            retired.append(replaced)
        }
        #expect(changed && list.selected === next)
        #expect(!list.add(next, onReplacement: { retired.append($0) }))
        #expect(!list.remove(old))
        #expect(retired.count == 1 && retired.first === old)
    }

    @Test func conflictingSerialOnSamePortWaits() {
        let list = Devices(), first = Device(12, "A"), second = Device(12, "B")
        #expect(list.add(first))
        #expect(!list.add(second, sessionActive: true, identity: { $0.identity }))
        #expect(list.selected === first)
        #expect(list.remove(first))
        #expect(list.selected === second)
    }

    @Test("An unrelated body waits during a session, but can replace an idle selection")
    func secondBody() throws {
        for active in [true, false] {
            let list = Devices(), first = Device(0, ""), second = Device(0, "")
            #expect(list.add(first))
            let generation = list.generation
            let changed = list.add(second, sessionActive: active, identity: { $0.identity })
            #expect(changed == !active)
            if active {
                try list.check(first, generation)
                #expect(list.remove(first))
            } else {
                #expect(!list.contains(first))
                #expect(!list.remove(first))
            }
            #expect(list.selected === second)
        }
    }

    @Test("Cassini hooks and both open signatures are available without browsing")
    func transportAPI() {
        let transport = ImageCaptureTransport()
        let _: any PTPTransport = transport
        let handler: @MainActor () -> Void = {}
        transport.onChange = handler
        #expect(transport.arrival == 0)
        let _: @MainActor (Duration) async throws -> Void = transport.open(timeout:)
        let _: @MainActor (Duration, Duration?) async throws -> Void = transport.open(timeout:catalogTimeout:)
    }

    @Test("A replacement can arrive first. Duplicate removal and removal of a candidate are harmless")
    func arrivalOrder() throws {
        let list = Devices(), a = Device(), b = Device(), c = Device()
        #expect(list.add(a))
        let generation = list.generation
        #expect(!list.add(a))
        #expect(!list.add(b))
        #expect(!list.add(c))
        #expect(!list.remove(c))
        try list.check(a, generation)
        #expect(list.remove(a))
        #expect(!list.remove(a))
        #expect(list.selected === b)
        #expect(throws: CameraError.self) { try list.check(a, generation) }
        #expect(throws: CameraError.self) { try list.check(b, generation) }
        try list.check(b, list.generation)
        list.reset()
        #expect(list.selected == nil)
    }

    @Test("A lost selection fails requests and a delayed completion cannot settle the next one")
    func unplug() async throws {
        let list = Devices(), a = Device(), b = Device()
        _ = list.add(a)
        _ = list.add(b)
        let replies = AsyncStream.makeStream(of: Reply.self)
        var iterator = replies.stream.makeAsyncIterator()
        let first = Task { @MainActor in
            try await list.request(timeout: .seconds(5), description: "old") { (reply: @escaping Reply) in
                replies.continuation.yield(reply)
            }
        }
        let stale = await iterator.next()
        #expect(list.requestPending)
        #expect(list.remove(a))
        await #expect(throws: CameraError.disconnected("the USB session ended during a request")) { try await first.value }
        #expect(!list.requestPending)
        let value: Int = try await list.request(timeout: .seconds(5), description: "new") { reply in
            stale?(.success(-1))
            reply(.success(42))
            reply(.success(0))
        }
        #expect(value == 42)
        #expect(!list.requestPending)
    }

    @Test("Timeout and session close invalidate old callbacks even without physical removal")
    func timeout() async throws {
        let list = Devices(), a = Device()
        _ = list.add(a)
        let original = list.generation
        await #expect(throws: CameraError.timeout("missing")) {
            try await list.request(timeout: .zero, description: "missing") { (_: Reply) in }
        }
        #expect(!list.requestPending)
        list.invalidate()
        #expect(throws: CameraError.self) { try list.check(a, original) }
        #expect(list.selected === a)
    }

    @Test("A session close interrupts all outstanding card reads without removing the device")
    func simultaneousReads() async {
        let list = Devices(), a = Device()
        _ = list.add(a)
        let replies = AsyncStream.makeStream(of: Reply.self)
        let requests = (0 ..< 2).map { _ in
            Task { @MainActor in
                try await list.request(timeout: .seconds(5), description: "card read") { (reply: @escaping Reply) in
                    replies.continuation.yield(reply)
                }
            }
        }
        var iterator = replies.stream.makeAsyncIterator()
        let first = await iterator.next(), second = await iterator.next()
        list.invalidate()
        first?(.success(1))
        second?(.success(2))
        for request in requests {
            await #expect(throws: CameraError.disconnected("the USB session ended during a request")) {
                try await request.value
            }
        }
        #expect(!list.requestPending)
        #expect(list.selected === a)
    }

    @Test("A cancelled discovery wait wakes before its deadline")
    func discovery() async {
        let signal = MainSignal()
        let waiting = Task { @MainActor in await signal.wait(timeout: .seconds(120)) }
        await Task.yield()
        waiting.cancel()
        #expect(await !waiting.value)
    }

    @Test("A stale or malformed response is never accepted as a successful command")
    func response() throws {
        let response = PTPContainer(type: PTP.ContainerType.response, code: PTP.Response.ok,
                                    transactionID: 42, params: [7]).pack()
        let data = Data([3])
        let valid = try ImageCaptureTransport.decodeResponse(response, data: data, transactionID: 42)
        #expect(valid.isOK && !valid.responseMissing)
        #expect(valid.params == [7])
        #expect(valid.data == data)
        #expect(try ImageCaptureTransport.decodeResponse(Data(), data: data, transactionID: 42).responseMissing)
        #expect(throws: CameraError.self) {
            try ImageCaptureTransport.decodeResponse(response, data: data, transactionID: 9)
        }
        for bytes in [response.prefix(1), response.prefix(8), response.dropLast(), response + Data(count: 4),
                      PTPContainer.command(PTP.Response.ok, transactionID: 42).pack()] {
            #expect(throws: CameraError.self) {
                try ImageCaptureTransport.decodeResponse(bytes, data: data, transactionID: 42)
            }
        }
    }
}
