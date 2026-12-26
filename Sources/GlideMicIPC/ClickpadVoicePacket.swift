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

/// Only the requested clickpad model may supply speech. Neither serial numbers
/// nor Bluetooth addresses cross XPC. A charging interface is never a candidate.
public struct ClickpadMicrophone {
    public let device: IOHIDDevice
    public let address: String
    public let identifier: String
    private let soleButton: SoleRemote?
    public var soleRemote: Bool { soleButton != nil }

    /// Both XPC peers validate the product before looking up a microphone.
    public static func modelNumber(for product: Int) -> String? {
        switch product {
        case 0x0314: "A2540"
        case 0x0315: "A2854"
        case 0x0316: "A3592"
        default: nil
        }
    }

    public static func supports(product: Int) -> Bool {
        modelNumber(for: product) != nil
    }

    public static func find(product: Int) -> Self? {
        guard supports(product: product) else { return nil }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        let matches: [[String: Any]] = SoleRemote.vendors.map { vendor in
            [kIOHIDVendorIDKey: vendor, kIOHIDProductIDKey: product,
             kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 4,
             kIOHIDTransportKey: "Bluetooth Low Energy"]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, devices.count == 1,
              let device = devices.first,
              let identifier = IOHIDDeviceGetProperty(device, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String,
              !identifier.isEmpty, let address = IOHIDDeviceGetProperty(device, "DeviceAddress" as CFString) as? String
        else { return nil }
        // PacketLogger can redact addresses on an already established link.
        // Only allow signature matching if this is the Mac's sole wireless
        // Siri Remote. Never attempt to connect or query the Bluetooth daemon.
        return Self(device: device, address: address, identifier: identifier,
                    soleButton: SoleRemote(product: product, identifier: identifier))
    }

    public func monitorSoleRemote(on queue: DispatchQueue, lost: @escaping () -> Void) -> (() -> Void)? {
        soleButton?.monitor(on: queue, lost: lost)
    }
}

/// Check source uniqueness without opening a button device. The A1962's
/// first-generation packets have no device ID, so a second first-generation
/// remote must end the hold, even if it connects after capture begins.
public struct SoleRemote {
    fileprivate static let vendors = [0x004C, 0x05AC]
    private let buttons: IOHIDManager
    private let soleButton: IOHIDDevice
    private let firstGenerationOnly: Bool

    public static func whiteRingRemote() -> Self? {
        SoleRemote(product: 0x026D, identifier: nil, firstGenerationOnly: true)
    }

    fileprivate init?(product: Int, identifier: String?, firstGenerationOnly: Bool = false) {
        let buttons = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        // One registration supplies both the initial device and all subsequent
        // matches. A failed registration cannot leave a partial list of models.
        let keys: [String: Int] = [kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 1]
        IOHIDManagerSetDeviceMatching(buttons, keys as CFDictionary)
        let devicesWithButtons = IOHIDManagerCopyDevices(buttons) as? Set<IOHIDDevice> ?? []
        let remotes = devicesWithButtons.filter { Self.isWirelessRemote($0, firstGenerationOnly) }
        guard remotes.count == 1, let button = remotes.first,
              IOHIDDeviceGetProperty(button, kIOHIDProductIDKey as CFString) as? Int == product else { return nil }
        if let identifier {
            guard IOHIDDeviceGetProperty(button, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String == identifier
            else { return nil }
        }
        self.buttons = buttons
        self.soleButton = button
        self.firstGenerationOnly = firstGenerationOnly
    }

    private static func isWirelessRemote(_ device: IOHIDDevice, _ firstGenerationOnly: Bool) -> Bool {
        guard let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int,
              let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int,
              vendors.contains(vendor),
              product == 0x0266 || product == 0x026D ||
                (!firstGenerationOnly && ClickpadMicrophone.supports(product: product)) else { return false }
        return (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String)?.uppercased() != "USB"
    }

    private final class Observer {
        let selection: SoleRemote
        let lost: () -> Void
        init(_ selection: SoleRemote, lost: @escaping () -> Void) {
            self.selection = selection
            self.lost = lost
        }
    }

    /// Watch the same set that qualified the fallback. The independent manager
    /// only watches attachment changes and never opens the button interfaces.
    /// Cancel on the capture queue at the end of this hold.
    public func monitor(on queue: DispatchQueue, lost: @escaping () -> Void) -> () -> Void {
        let observer = Observer(self, lost: lost)
        let context = Unmanaged.passUnretained(observer).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(buttons, { context, result, _, button in
            guard let context else { return }
            let observer = Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue()
            let selection = observer.selection
            if result != kIOReturnSuccess || (button !== selection.soleButton &&
                    SoleRemote.isWirelessRemote(button, selection.firstGenerationOnly)) {
                observer.lost()
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(buttons, { context, result, _, button in
            guard let context else { return }
            let observer = Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue()
            if result != kIOReturnSuccess || button === observer.selection.soleButton { observer.lost() }
        }, context)
        IOHIDManagerSetDispatchQueue(buttons, queue)
        IOHIDManagerSetCancelHandler(buttons) { [buttons] in withExtendedLifetime((buttons, observer)) {} }
        IOHIDManagerActivate(buttons)
        return { [buttons] in IOHIDManagerCancel(buttons) }
    }
}
