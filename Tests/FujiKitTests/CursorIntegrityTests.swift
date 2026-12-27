import Foundation
import Testing
@testable import FujiKit

// Hold a real suspension point between the name and the remaining writes.
private actor PausedSlotWrite: PTPTransport {
    let body = FakePTPCamera()
    let named = SessionGate()
    let resume = SessionGate()

    func open(timeout: Duration) async throws { try await body.open(timeout: timeout) }
    func close() async { await body.close() }
    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        let result = try await body.transact(op, params: params, dataOut: dataOut, timeout: timeout)
        if op == PTP.Op.setDevicePropValue && params == [UInt32(FujiProp.name)] {
            await named.signal()
            await resume.wait()
        }
        return result
    }
}

private actor LostSlotResponse: PTPTransport {
    let body = FakePTPCamera()
    func open(timeout: Duration) async throws { try await body.open(timeout: timeout) }
    func close() async { await body.close() }
    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        var reply = try await body.transact(op, params: params, dataOut: dataOut, timeout: timeout)
        if op == PTP.Op.setDevicePropValue, params == [UInt32(FujiProp.filmSimulation)] {
            reply.responseMissing = true
        }
        return reply
    }
}

@Suite("Slot transaction integrity")
struct CursorIntegrityTests {
    @Test("A slot write owns the cursor from selection through readback", .timeLimit(.minutes(1)))
    func overlappingCursorSelectionRefused() async throws {
        let transport = PausedSlotWrite()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        let before = await transport.body.slots[1]
        let base = try await camera.readSlot(3)
        let start = await transport.body.commands.count
        let recipe = Recipe(name: "Test", filmSim: .velvia)
        let first = Task { try await camera.writeSlot(3, recipe: recipe, base: base.rawProps) }
        await transport.named.wait()
        let busy = CameraError.invalid("A slot operation is already in progress.")
        await #expect(throws: busy) { try await camera.selectSlot(1) }
        await #expect(throws: busy) { try await camera.readSlot(1) }
        await #expect(throws: busy) { try await camera.writeSlot(1, recipe: recipe) }
        await #expect(throws: busy) { try await camera.writeProp(FujiProp.slot, PTPPack.u16(1)) }
        await transport.resume.signal()
        let report = try await first.value
        #expect(report.isClean)
        #expect(await transport.body.slots[1] == before)

        let commands = await transport.body.commands.dropFirst(start)
        let set = PTP.Op.setDevicePropValue, get = PTP.Op.getDevicePropValue
        let ids = report.written.map(\.propID)
        let expectedOps = [set, get, set] + Array(repeating: set, count: ids.count)
            + Array(repeating: get, count: ids.count + 1)
        let expectedIDs = [FujiProp.slot, FujiProp.slot, FujiProp.name] + ids + ids + [FujiProp.name]
        #expect(commands.map(\.op) == expectedOps)
        #expect(commands.map(\.params) == expectedIDs.map { [UInt32($0)] })
        #expect(commands.first?.dataOut == PTPPack.u16(3))
        try await camera.selectSlot(2)
        #expect(await transport.body.selected == 2)
    }

    @Test func restorePreflightsEverySlotAndRecipe() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        let valid = try await camera.readSlot(1)
        var second = valid
        second.slot = 2
        second.props.removeAll()
        let invalid = second
        let writes = await transport.writes.count
        await #expect(throws: CameraError.self) { try await camera.restore([valid, invalid]) }
        await #expect(throws: CameraError.self) { try await camera.restore([valid, valid]) }
        await #expect(throws: CameraError.self) {
            try await camera.writeSlot(1, recipe: Recipe(name: "Bad", filmSim: .provia, shadow: .nan))
        }
        #expect(await transport.writes.count == writes)
        try await camera.selectSlot(2)
    }

    @Test func numericOverflowNeverProducesAPartialPlan() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        for value in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            #expect(throws: LiveCodecError.self) { try LiveExposure.aperture(value) }
            var preset = PresetValues()
            preset.clarity = value
            #expect(SlotEncoder.plan(slot: 1, name: "x", values: preset).isEmpty)
            await #expect(throws: CameraError.self) { try await camera.writeSlot(1, name: "x", values: preset) }
        }
        var preset = PresetValues()
        preset.colorChrome = .max
        #expect(SlotEncoder.presetProps(preset).isEmpty)
        #expect(await transport.writes.isEmpty)
    }

    @Test func malformedCursorAndUnrestorableSlotWidthsStopBeforeContentWrites() async throws {
        for id in [FujiProp.slot, FujiProp.imageQuality, FujiProp.filmSimulation] {
            let fake = FakePTPCamera()
            let camera = FujiCamera(transport: fake, timing: .immediate)
            try await camera.connect()
            await fake.configure { $0.readBackOverride[id] = Data([1]) }
            await #expect(throws: CameraError.self) {
                try await USBQualification.run(camera, qualifyUnverifiedFirmware: true, host: "test") { _, _ in
                    Issue.record("Incomplete backup was accepted")
                    return "unexpected"
                }
            }
            #expect(await fake.writes.allSatisfy { $0.propID == FujiProp.slot })
        }
    }

    @Test func missingResponseRequiresReadbackAndCannotPassQualification() async throws {
        let transport = LostSlotResponse()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        let original = await transport.body.slots
        let result = try await USBQualification.run(camera, qualifyUnverifiedFirmware: true, host: "test") { _, _ in "memory" }
        #expect(result.record.result == .notQualified)
        #expect(result.record.checks.write.result == .failed)
        #expect(result.record.checks.write.detail.contains("missing PTP"))
        #expect(result.record.checks.readback.result == .passed)
        #expect(await transport.body.slots == original)
        await transport.body.configure { $0.ignoreWrites = [FujiProp.filmSimulation] }
        let report = try await camera.writeSlot(3, recipe: USBQualification.testLook, verify: false)
        #expect(report.missingResponses == [FujiProp.filmSimulation])
        #expect(!report.isClean && !report.mismatched.isEmpty)
        await #expect(throws: CameraError.self) {
            try await camera.writeProp(FujiProp.filmSimulation, PTPPack.u16(1))
        }
    }

    @Test func changesAfterBackupBlockGuardedWritersAndRestore() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        let before = try await camera.readSlot(2)
        try await camera.renameSlot(2, to: "Newer")
        let count = await transport.writes.count
        await #expect(throws: CameraError.self) {
            try await camera.writeChecked(before, recipe: Recipe(name: "Old", filmSim: .velvia))
        }
        await #expect(throws: CameraError.self) {
            try await camera.writeChecked(before, name: "Edit", values: before.values)
        }
        await #expect(throws: CameraError.self) {
            try await camera.renameSlot(2, to: "Replacement", checking: before)
        }
        await #expect(throws: CameraError.self) {
            try await camera.withExclusiveWorkflow { owner in
                try await USBQualification.writeAndReadBack(camera, owner: owner, look: USBQualification.testLook, base: before, slot: 2, log: { _ in })
            }
        }
        await #expect(throws: CameraError.self) {
            try await camera.restore([before], checking: [before])
        }
        let current = try await camera.readSlot(2)
        try await camera.selectSlot(1)
        await #expect(throws: CameraError.self) {
            try await camera.withExclusiveWorkflow { owner in
                try await camera.restoreQualification(before, checking: current, owner: owner)
            }
        }
        #expect(await transport.writes.dropFirst(count).allSatisfy { $0.propID == FujiProp.slot })
    }

    @Test func ignoredRenameIsNotSuccess() async throws {
        let transport = FaultInjectingPTPTransport(ignoreWrites: [FujiProp.name])
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        await #expect(throws: CameraError.self) { try await camera.renameSlot(4, to: "Renamed") }
        await #expect(throws: CameraError.self) { try await camera.renameSlot(4, to: "A\0B") }
    }
}

extension CursorIntegrityTests {
    @Test func priorityMaskedDRRestoresAndProposesButAutoIsRefused() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.configure {
            $0.maskDRUnderPriority = true
            $0.slots[7]?[FujiProp.dRangePriority] = PTPPack.u16(1)
        }
        let camera = FujiCamera(transport: fake, timing: .immediate)
        try await camera.connect()
        let backup = try await camera.backup()
        let before = try #require(backup.slots.first { $0.slot == 7 })
        #expect(before.rawProps.first { $0.id == FujiProp.dynamicRange }?.bytes == PTPPack.u16(0xffff))

        // Replacing priority is a projection loss independent of whether the backup can be restored.
        let placements = [FujiSettingsFile.LookPlacement(slot: 7, recipe: USBQualification.testLook)]
        let policy = LookProposal.Policy(requireStrictProjection: false)
        let proposal = try LookProposal.proposeLoad(placements: placements, against: backup, policy: policy)
        try LookProposal.verify(proposal, against: backup)
        let edited = try await camera.writeChecked(before, recipe: USBQualification.testLook)
        #expect(edited.isClean)
        let start = await fake.writes.count
        let reports = try await camera.restore([before])
        let report = try #require(reports.first)
        #expect(report.isClean)
        #expect(report.mismatched.isEmpty)
        #expect(try await camera.readSlot(7) == before)
        let drWrites = await fake.writes.dropFirst(start).filter {
            $0.propID == FujiProp.dynamicRange || $0.propID == FujiProp.dRangePriority
        }
        #expect(drWrites == [
            PropWrite(propID: FujiProp.dRangePriority, bytes: PTPPack.u16(0)),
            PropWrite(propID: FujiProp.dynamicRange, bytes: PTPPack.u16(100)),
            PropWrite(propID: FujiProp.dRangePriority, bytes: PTPPack.u16(1))
        ])

        await fake.configure {
            $0.slots[7]?[FujiProp.dRangePriority] = PTPPack.u16(0)
            $0.slots[7]?[FujiProp.dynamicRange] = PTPPack.u16(0xffff)
            $0.ignoreWrites = [FujiProp.dRangePriority]
        }
        let auto = try await camera.backup()
        #expect(throws: LookProposalError.self) {
            try LookProposal.proposeLoad(placements: placements, against: auto, policy: policy)
        }
        let failed = try await camera.restore([before])
        #expect(failed.first?.isClean == false)
        #expect(failed.first?.mismatched.contains { $0.contains(hex16(FujiProp.dRangePriority)) } == true)
        #expect(failed.first?.mismatched.contains { $0.contains(hex16(FujiProp.dynamicRange)) } == true)
    }

    @Test func drAutoRefusedBeforeContentWrites() async throws {
        let fake = FakePTPCamera()
        await fake.configure {
            $0.firmware = "1.32"
            $0.slots[7]?[FujiProp.dynamicRange] = PTPPack.u16(0xffff)
            $0.slots[7]?[FujiProp.dRangePriority] = PTPPack.u16(0)
        }
        let original = await fake.slots
        let bank = (1...7).map { n in
            SlotSnapshot(slot: n, name: "C\(n)", rawProps: original[n]!.compactMap {
                $0.key == FujiProp.name ? nil : RawProp(id: $0.key, bytes: $0.value)
            })
        }
        let backup = SlotBackup(model: "X100VI", serial: "12345678", firmware: "1.32", slots: bank)
        let error = CameraError.invalid("C7 contains dynamic range (DR Auto) which cannot be losslessly restored. Nothing was written.")
        let camera = FujiCamera(transport: fake, timing: .immediate)
        try await camera.connect()
        #expect(throws: error) { try USBQualification.requireRestorableBank(backup, target: 7) }
        await #expect(throws: error) { try await camera.restore(bank) }
        await #expect(throws: error) { try await camera.writeChecked(bank[6], recipe: USBQualification.testLook) }
        #expect(await fake.writes.isEmpty)
        await #expect(throws: error) {
            try await USBQualification.run(camera, qualifyUnverifiedFirmware: false, host: "test") { _, _ in
                Issue.record("Invalid undo accepted")
                return "unexpected"
            }
        }
        let link = CameraLink(transport: fake, timing: .immediate)
        await #expect(throws: error) {
            try await link.load(placements: [.init(slot: 1, recipe: USBQualification.testLook),
                                             .init(slot: 7, recipe: USBQualification.testLook)],
                                onBackup: { _ in Issue.record("Invalid undo accepted") })
        }
        var saved = backup
        var valid = bank[0]
        valid.slot = 7
        saved.slots = [valid]
        await #expect(throws: error) {
            try await link.restore(saved, onBackup: { _ in Issue.record("Invalid pre-restore undo accepted") })
        }
        #expect(await fake.writes.allSatisfy { $0.propID == FujiProp.slot })
        #expect(await fake.slots == original)
    }

    @Test func lossyCodesRefusedButGrainAndPriorityRoundTrip() async throws {
        let fake = FakePTPCamera()
        let camera = FujiCamera(transport: fake, timing: .immediate)
        try await camera.connect()
        await fake.configure {
            $0.slots[7]?[FujiProp.grain] = PTPPack.u16(7)
            $0.slots[7]?[FujiProp.dRangePriority] = PTPPack.u16(2)
            $0.slots[7]?[FujiProp.dynamicRange] = PTPPack.u16(0xffff)
        }
        let good = try await camera.readSlot(7)
        try good.requireLosslessRestore(for: "X100VI")
        for id in [FujiProp.grain, FujiProp.highISONR, FujiProp.highlight] {
            var bad = good
            let index = try #require(bad.props.firstIndex { $0.id == id })
            bad.props[index].hex = id == FujiProp.highISONR ? "3412" : "0080"
            #expect(throws: CameraError.self) { try bad.requireLosslessRestore(for: "X100VI") }
        }
    }

    // Suspend in workflow callbacks outside the individual cursor transactions.
    @Test(arguments: [true, false])
    func qualificationBlocksReconnectAndRename(reconnect: Bool) async throws {
        let fake = FakePTPCamera()
        let camera = FujiCamera(transport: fake, timing: .immediate)
        try await camera.connect()
        let original = await fake.slots
        let gate = DispatchSemaphore(value: 0)
        let paused = AsyncStream.makeStream(of: Void.self)
        let run = Task {
            defer { paused.continuation.finish() }
            return try await USBQualification.run(camera, qualifyUnverifiedFirmware: true, host: "test",
                keepBackup: { _, _ in "memory" }, log: { line in
                    if reconnect ? line.hasPrefix("X100VI ") : line.contains("independent readback") {
                        paused.continuation.yield()
                        if gate.wait(timeout: .now() + 5) == .timedOut { Issue.record("Test gate timed out") }
                    }
                })
        }
        var iterator = paused.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        let busy = CameraError.invalid("A slot operation is already in progress.")
        let count = await fake.commands.count
        if reconnect {
            await fake.configure { $0.serialNumber = "camera B" }
            await camera.disconnect()
            await #expect(throws: busy) { try await camera.connect() }
            #expect(await camera.deviceInfo.serialNumber == "12345678")
            #expect(await !fake.closed)
        } else {
            await #expect(throws: busy) { try await camera.renameSlot(7, to: "Other") }
            await #expect(throws: busy) { try await camera.readSlot(7) }
            await #expect(throws: busy) { try await camera.selectSlot(1) }
            await #expect(throws: busy) { try await camera.writeSlot(7, recipe: USBQualification.testLook) }
            await #expect(throws: busy) { try await camera.restore([]) }
        }
        #expect(await fake.commands.count == count)
        gate.signal()
        #expect(try await run.value.record.result == .passedCurrentSession)
        #expect(await fake.slots == original)
        try await camera.selectSlot(1)
    }
}
