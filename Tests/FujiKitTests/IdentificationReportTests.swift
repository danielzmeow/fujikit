#if os(macOS)
import Foundation
import Testing
@testable import fuji

@Suite("Public identification preview")
struct IdentificationReportTests {
    @Test func allowlist() throws {
        let raw = IdentificationReport(model: "X-T5 /Users/private", firmware: "1.32 SERIAL",
                                       properties: [0xD18C, 0xD18C, 0xD1A5, 0xD1A6], simulated: true)
        let data = try JSONEncoder().encode(raw)
        let report = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(report.keys) == ["format", "operation", "tool", "toolVersion", "platform", "method",
                                     "model", "firmware", "advertisedSlotProperties", "result"])
        #expect(raw.model == "unknown" && raw.firmware == "unknown")
        #expect(raw.advertisedSlotProperties == 2 && raw.method == "simulator")
        let known = IdentificationReport(model: "FUJIFILM X100VI", firmware: "Ver 1.10", properties: [], simulated: false)
        #expect(known.model == "X100VI" && known.firmware == "1.10")
    }
}
#endif
