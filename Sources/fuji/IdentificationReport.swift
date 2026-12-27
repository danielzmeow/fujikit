#if os(macOS)
import Foundation
import FujiKit

/// Construct from allowlisted fields. Never serialize a DeviceInfo or log its bytes.
struct IdentificationReport: Encodable {
    let format = "fujikit.identification.v1"
    let operation = "usb.identify"
    let tool = "fuji"
    let toolVersion = MCPServer.serverVersion
    let platform: String
    let method: String
    let model: String
    let firmware: String
    let advertisedSlotProperties: Int
    let result = "identified"

    init(model raw: String, firmware version: String, properties: [UInt16], simulated: Bool) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        platform = "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        method = simulated ? "simulator" : "read_only_usb"
        model = CameraCompatibility.model(raw)?.name ?? "unknown"
        let normalized = BLESlotWriter.normalizeFirmware(version) ?? ""
        firmware = normalized.wholeMatch(of: /[0-9]{1,2}\.[0-9]{2}/) == nil ? "unknown" : normalized
        advertisedSlotProperties = Set(properties).filter { (0xD18C...0xD1A5).contains($0) }.count
    }
}

extension CLI {
    static func identificationReport(_ options: Options) async throws {
        guard options.flags.contains("--report"), options.flags.isSubset(of: ["--report", "--rehearse"]),
              options.positional.isEmpty, options.values.isEmpty, options.parseError == nil else {
            throw CameraError.invalid("Use info --report alone or with --rehearse. No report created.")
        }
        let simulated = options.flags.contains("--rehearse")
        let transport: any PTPTransport
        if simulated {
            transport = RehearsalSlotCamera()
        } else {
            transport = ImageCaptureTransport(catalogTimeout: options.catalog)
        }
        // Only request identity. Do not request a property, select a slot or use verbose traces.
        do {
            try await transport.open(timeout: options.timeout)
            let reply = try await transport.command(PTP.Op.getDeviceInfo)
            guard reply.isOK, !reply.responseMissing, let info = try? PTPDeviceInfo(parsing: reply.data), !info.model.isEmpty else {
                throw CameraError.invalid("Incomplete device information.")
            }
            await transport.close()
            printJSON(IdentificationReport(model: info.model, firmware: info.deviceVersion,
                                           properties: info.properties, simulated: simulated))
        } catch {
            await transport.close()
            throw CameraError.invalid("Identification failed. Check the USB connection and permissions. No report created.")
        }
    }
}
#endif
