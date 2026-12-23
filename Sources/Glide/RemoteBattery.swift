import Foundation
import GlideCore
import IOKit.ps
import notify

struct RemoteIdentity: Equatable {
    let product: Int
    let identifier: String?
}

struct RemoteBattery: Equatable {
    let percent: Int
    let charging: Bool

    var label: String { "\(percent)%" + (charging ? " · Charging" : "") }

    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        let step = ((percent + 12) / 25) * 25
        return "battery.\(step)percent"
    }

    static func match(_ device: RemoteIdentity, sources: [[String: Any]]) -> RemoteBattery? {
        guard RemoteReport.products.contains(device.product) else { return nil }
        let candidates = sources.filter {
            guard let vendor = $0[kIOPSVendorIDKey] as? Int else { return false }
            return RemoteReport.vendors.contains(vendor)
                && $0[kIOPSProductIDKey] as? Int == device.product
                && $0[kIOPSIsPresentKey] as? Bool != false
        }
        let selected: [String: Any]
        if let id = device.identifier, !id.isEmpty {
            let matches = candidates.filter {
                ($0["Accessory Identifier"] as? String)?.caseInsensitiveCompare(id) == .orderedSame
            }
            if matches.count == 1 {
                selected = matches[0]
            } else {
                // Older services sometimes omit the ID. Never fall back from
                // an explicit mismatch or choose between two similar remotes.
                guard candidates.count == 1, candidates[0]["Accessory Identifier"] == nil else { return nil }
                selected = candidates[0]
            }
        } else {
            guard candidates.count == 1 else { return nil }
            selected = candidates[0]
        }
        guard let capacity = selected[kIOPSCurrentCapacityKey] as? Int,
              let maximum = selected[kIOPSMaxCapacityKey] as? Int,
              maximum > 0, (0...maximum).contains(capacity) else { return nil }
        let percent = Int((100 * Double(capacity) / Double(maximum)).rounded())
        return RemoteBattery(percent: percent, charging: selected[kIOPSIsChargingKey] as? Bool ?? false)
    }

    // IOPSCopyPowerSourcesInfo excludes Bluetooth accessories. Resolve the
    // accessory snapshot API at runtime so an OS change only hides the battery.
    // See Apple's IOKitUser/ps.subproj/IOPowerSourcesPrivate.h.
    private typealias CopySources = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private static let copySources: CopySources? = {
        let defaultScope = UnsafeMutableRawPointer(bitPattern: -2) // Darwin RTLD_DEFAULT
        guard let symbol = dlsym(defaultScope, "IOPSCopyPowerSourcesByType") else { return nil }
        return unsafeBitCast(symbol, to: CopySources.self)
    }()

    static func read(_ device: RemoteIdentity) -> RemoteBattery? {
        let accessories: Int32 = 4 // kIOPSSourceForAccessories
        guard let snapshot = copySources?(accessories)?.takeRetainedValue(),
              let references = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        let sources = references.compactMap {
            IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any]
        }
        return match(device, sources: sources)
    }
}

/// Each attachment owns its subscription. Discard pending results as soon
/// as that connection ends. No Bluetooth queries run on the input path.
final class RemoteBatteryMonitor {
    private let update: (RemoteBattery?) -> Void
    private var tokens: [Int32] = []

    init(device: RemoteIdentity, update: @escaping (RemoteBattery?) -> Void) {
        self.update = update
        let queue = DispatchQueue(label: "Glide.Battery", qos: .utility)
        let refresh = { [weak self] in
            let battery = RemoteBattery.read(device)
            DispatchQueue.main.async { [weak self] in self?.update(battery) }
        }
        for suffix in ["attach", "source", "timeremaining"] {
            var token: Int32 = 0
            let name = "com.apple.system.accpowersources." + suffix
            if notify_register_dispatch(name, &token, queue, { _ in refresh() }) == 0 {
                tokens.append(token)
            }
        }
        queue.async { refresh() }
    }

    deinit { for token in tokens { notify_cancel(token) } }
}
