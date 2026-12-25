import Foundation
import IOKit.hid

/// An ATT value can end at the declared Opus length or have fixed-size
/// padding. Never read beyond the A3592's advertised 208-byte report.
public struct ClickpadVoicePacket {
    public static let maxPayload = 208
    public static let opusLength = 2...(maxPayload - 5)
    public let sequence: UInt16
    public let opus: Data

    public init?(bytes: ArraySlice<UInt8>) {
        guard (7...Self.maxPayload).contains(bytes.count) else { return nil }
        let start = bytes.startIndex
        let length = Int(bytes[start + 4])
        guard Self.opusLength.contains(length), length <= bytes.count - 5,
              bytes.count == length + 5 || bytes.count == 99 || bytes.count == Self.maxPayload,
              bytes[start + 5] == 0xB8 else { return nil }
        sequence = UInt16(bytes[start + 2]) | UInt16(bytes[start + 3]) << 8
        opus = Data(bytes[(start + 5)..<(start + 5 + length)])
    }
}

/// Only one A3592 may supply speech. Neither serial numbers nor Bluetooth
/// addresses need to cross XPC. A charging interface is never a candidate.
public struct ClickpadMicrophone {
    public let device: IOHIDDevice
    public let address: String
    public let identifier: String
    public let soleRemote: Bool

    public static func find() -> Self? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        let match: [String: Any] = [
            kIOHIDVendorIDKey: 0x004C, kIOHIDProductIDKey: 0x0316,
            kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 4,
            kIOHIDTransportKey: "Bluetooth Low Energy"
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, devices.count == 1,
              let device = devices.first,
              let identifier = IOHIDDeviceGetProperty(device, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String,
              !identifier.isEmpty, let address = IOHIDDeviceGetProperty(device, "DeviceAddress" as CFString) as? String
        else { return nil }
        // PacketLogger can redact addresses on an already established link.
        // Only allow signature matching if this is the Mac's sole wireless
        // Siri Remote. Never attempt to connect or query the Bluetooth daemon.
        let buttons = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        let keys: [String: Int] = [kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 1]
        IOHIDManagerSetDeviceMatching(buttons, keys as CFDictionary)
        let devicesWithButtons = IOHIDManagerCopyDevices(buttons) as? Set<IOHIDDevice> ?? []
        let remotes = devicesWithButtons.filter { button in
            guard let vendor = IOHIDDeviceGetProperty(button, kIOHIDVendorIDKey as CFString) as? Int,
                  let product = IOHIDDeviceGetProperty(button, kIOHIDProductIDKey as CFString) as? Int,
                  [0x004C, 0x05AC].contains(vendor),
                  [0x0266, 0x026D, 0x0314, 0x0315, 0x0316].contains(product) else { return false }
            return IOHIDDeviceGetProperty(button, kIOHIDTransportKey as CFString) as? String != "USB"
        }
        let single = remotes.count == 1 && remotes.contains {
            IOHIDDeviceGetProperty($0, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String == identifier
        }
        return Self(device: device, address: address, identifier: identifier, soleRemote: single)
    }
}
