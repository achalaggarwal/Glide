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
    private let buttons: IOHIDManager
    private let soleButton: IOHIDDevice?
    public var soleRemote: Bool { soleButton != nil }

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
        // One registration supplies both the initial device and all subsequent
        // matches. A failed registration cannot leave a partial list of models.
        let keys: [String: Int] = [kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 1]
        IOHIDManagerSetDeviceMatching(buttons, keys as CFDictionary)
        let devicesWithButtons = IOHIDManagerCopyDevices(buttons) as? Set<IOHIDDevice> ?? []
        let remotes = devicesWithButtons.filter(isWirelessRemote)
        let button = remotes.count == 1 ? remotes.first : nil
        let matchesID = button.map {
            IOHIDDeviceGetProperty($0, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String == identifier
        } ?? false
        return Self(device: device, address: address, identifier: identifier,
                    buttons: buttons, soleButton: matchesID ? button : nil)
    }

    private static func isWirelessRemote(_ device: IOHIDDevice) -> Bool {
        guard let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int,
              let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int,
              [0x004C, 0x05AC].contains(vendor),
              [0x0266, 0x026D, 0x0314, 0x0315, 0x0316].contains(product) else { return false }
        return (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String)?.uppercased() != "USB"
    }

    private final class Observer {
        let button: IOHIDDevice
        let lost: () -> Void
        init(_ button: IOHIDDevice, lost: @escaping () -> Void) {
            self.button = button
            self.lost = lost
        }
    }

    /// Watch the same set that qualified the fallback. The independent manager
    /// only watches attachment changes and never opens the button interfaces.
    /// Cancel on the capture queue at the end of this hold.
    public func monitorSoleRemote(on queue: DispatchQueue, lost: @escaping () -> Void) -> (() -> Void)? {
        guard let soleButton else { return nil }
        let observer = Observer(soleButton, lost: lost)
        let context = Unmanaged.passUnretained(observer).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(buttons, { context, result, _, button in
            guard let context else { return }
            let observer = Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue()
            if result != kIOReturnSuccess || (button !== observer.button && ClickpadMicrophone.isWirelessRemote(button)) {
                observer.lost()
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(buttons, { context, result, _, button in
            guard let context else { return }
            let observer = Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue()
            if result != kIOReturnSuccess || button === observer.button { observer.lost() }
        }, context)
        IOHIDManagerSetDispatchQueue(buttons, queue)
        IOHIDManagerSetCancelHandler(buttons) { [buttons] in withExtendedLifetime((buttons, observer)) {} }
        IOHIDManagerActivate(buttons)
        return { [buttons] in IOHIDManagerCancel(buttons) }
    }
}
