// FujiKit-owned fixtures shared with other languages. Run the actual wake flow and
// the actual USB preflight checks without opening a camera or network connection.
import Foundation
import Testing
@testable import FujiKit

@Suite("Portable camera cases")
struct PortableCameraCasesTests {
    private func cases<T: Decodable>(_ type: T.Type, in directory: String) throws -> [T] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("conformance/\(directory)/cases.json")
        return try JSONDecoder().decode([T].self, from: Data(contentsOf: url))
    }

    private struct WakeCase: Decodable {
        let `case`: String
        let events: [String]
        let want: Result

        struct Result: Decodable {
            let state: String
            let launches: Int
            let delaysMs: [Int]
        }
    }

    @Test("BLE wake v1 exercises subscription, stale replies, retry bounds and timeout")
    func wake() async throws {
        let vectors = try cases(WakeCase.self, in: "ble-wake-v1")
        #expect(vectors.count == 7)
        for vector in vectors {
            let events = vector.events
            let launch = try #require(events.firstIndex(of: "launch"))
            func values(_ input: ArraySlice<String>) throws -> [Data] {
                try input.map { hex in try #require(Data(hexString: hex)) }
            }
            let script = try WakeGATT(password: nil, apAnswers: values(events[(launch + 1)...]), stale: values(events[..<launch]))
            let state: String
            do {
                _ = try await FujiWifiWake.run(script)
                // Returning credentials after a timeout permits a join attempt but
                // does not constitute a positive AP_STATE notification.
                state = await script.timedOut ? "unconfirmed" : "launched"
            } catch FujiBLEError.busy {
                state = "busy"
            }
            let writes = await script.writes
            let steps = await script.steps
            #expect(steps.prefix(4) == ["subscribe a68e3f66", "read bf6dc9cf", "drain a68e3f66", "write 600655e6"])
            #expect(writes.allSatisfy { $0.0 == FujiBLE.functionLaunch && $0.1 == Data([3, 0]) })
            #expect(state == vector.want.state, "\(vector.case)")
            #expect(writes.count == vector.want.launches, "\(vector.case)")
            let delays = await script.retryDelays
            #expect(delays.count == vector.want.delaysMs.count, "\(vector.case)")
            for (elapsed, delay) in zip(delays, vector.want.delaysMs) {
                // Real scheduling can take longer. A retry must never be early.
                #expect(elapsed >= .milliseconds(delay), "\(vector.case)")
            }
        }
    }

    private struct ProfileCase: Decodable {
        let `case`: String
        let firmware: String?
        let slot: Int
        let property: String?
        let film: String?
        let want: String
    }

    @Test("X-T4 USB v1 exercises the firmware gate, slot bounds, film checks and property omission")
    func slotProfile() throws {
        let vectors = try cases(ProfileCase.self, in: "x-t4-usb-v1")
        #expect(vectors.count == 12)
        for vector in vectors {
            let decision = try preflight(vector)
            #expect(decision == vector.want, "\(vector.case)")
        }
    }

    private func preflight(_ vector: ProfileCase) throws -> String {
        let model = "X-T4"
        do { try CameraCompatibility.requireUSBWrite(model: model, firmware: vector.firmware) }
        catch CameraError.invalid { return "read-only" }
        do { try SlotBackup.validateTargets([vector.slot], protected: []) }
        catch CameraError.invalid { return "outside-slots" }
        guard let film = FilmSimulation(rawValue: vector.film ?? FilmSimulation.provia.rawValue) else {
            return "unverified-film"
        }
        let recipe = Recipe(name: "Profile", filmSim: film)
        do { try CameraCompatibility.requireRecipe(recipe, model: model) }
        catch CameraError.invalid { return "unavailable-film" }
        if let property = vector.property {
            let code = try #require(UInt16(property.dropFirst(2), radix: 16))
            #expect(SlotEncoder.writes(for: recipe).contains { $0.propID == code })
            if !SlotEncoder.writes(for: recipe, model: model).contains(where: { $0.propID == code }) { return "omit-setting" }
        }
        return "in-profile"
    }
}
