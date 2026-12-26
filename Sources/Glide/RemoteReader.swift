import Foundation
import IOKit.hid
import GlideCore
import OSLog

struct WiredRemote: Equatable {
    let model: RemoteModel
    let serialSuffix: String?

    static func suffix(of serial: String?) -> String? {
        guard let serial, serial.count >= 4,
              serial.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return String(serial.suffix(4))
    }
}

/// Match only Siri Remote button collections. The digitizer stays shared
/// with MultitouchSupport and the audio collection is never opened.
final class RemoteReader {
    var onConnection: (Int?, IOReturn?) -> Void = { _, _ in }
    var onEdge: (Control, Bool) -> Void = { _, _ in }
    private var manager: IOHIDManager?
    private typealias Recovery = RemoteRecovery<IOHIDDevice>
    private var recovery = Recovery()
    private var timer: Timer?
    private var failure: (product: Int?, code: IOReturn)?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Glide", category: "HID")
    private var capturing = false
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
    private var report = RemoteReport()
    private let mode = CFRunLoopMode.commonModes.rawValue
    private let exclusive = IOOptionBits(kIOHIDOptionsTypeSeizeDevice)

    static let products = RemoteReport.products

    struct VoiceSelection: Equatable {
        static let normal = VoiceSelection(enabled: [], trusted: true, mode: .normal)
        private let preferred: [Int]
        let products: [Int]

        init(enabled: [RemoteModel], trusted: Bool, mode: RemoteMode, testing: RemoteModel? = nil) {
            let models: [RemoteModel]
            switch mode {
            case .testButtons: models = []
            case .testMicrophone: models = testing.map { [$0] } ?? []
            case .normal: models = enabled
            }
            preferred = models.map(\.rawValue)
            let microphoneOnly = !trusted && (mode == .testMicrophone || !preferred.isEmpty)
            products = microphoneOnly ? preferred : RemoteReader.products
        }

        func ordered<Device>(_ devices: [Device], product: (Device) -> Int?) -> [Device] {
            guard !products.isEmpty else { return [] }
            guard !preferred.isEmpty else { return devices }
            func supports(_ device: Device) -> Bool { product(device).map(preferred.contains) ?? false }
            let supported = devices.filter(supports)
            if products == preferred { return supported }
            return supported + devices.filter { !supports($0) }
        }
    }
    var voiceSelection = VoiceSelection.normal

    private static func makeManager(products: [Int] = RemoteReader.products) -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        let matches = RemoteReport.vendors.flatMap { vendor in
            products.map { product in
                [kIOHIDVendorIDKey: vendor, kIOHIDProductIDKey: product,
                 kIOHIDPrimaryUsagePageKey: 0x0C, kIOHIDPrimaryUsageKey: 1]
            }
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        return manager
    }

    static func connectedRemotes() -> [RemoteIdentity] {
        let manager = makeManager()
        return devices(manager).compactMap(identity)
    }

    // Read metadata from a single USB button collection without opening it.
    // A charging cable can help identify a remote, but cannot confirm pairing.
    static func wiredRemote() -> WiredRemote? {
        let manager = makeManager()
        guard let matches = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return nil }
        let wired = matches.filter {
            (IOHIDDeviceGetProperty($0, kIOHIDTransportKey as CFString) as? String)?.uppercased() == "USB"
        }
        guard wired.count == 1, let device = wired.first,
              let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int,
              let model = RemoteModel(rawValue: product) else { return nil }
        let serial = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String
        return WiredRemote(model: model, serialSuffix: WiredRemote.suffix(of: serial))
    }

    var selectedRemote: RemoteIdentity? { recovery.selected.flatMap(Self.identity) }

    private static func identity(_ device: IOHIDDevice) -> RemoteIdentity? {
        guard let product = product(device) else { return nil }
        let id = IOHIDDeviceGetProperty(device, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String
        return RemoteIdentity(product: product, identifier: id)
    }

    private static func devices(_ manager: IOHIDManager) -> [IOHIDDevice] {
        let matches = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        return matches.filter { product($0) != nil }
    }

    private static func product(_ device: IOHIDDevice) -> Int? {
        func value(_ key: String) -> Int? { IOHIDDeviceGetProperty(device, key as CFString) as? Int }
        return buttonProduct(vendor: value(kIOHIDVendorIDKey), product: value(kIOHIDProductIDKey),
                             page: value(kIOHIDPrimaryUsagePageKey), usage: value(kIOHIDPrimaryUsageKey),
                             transport: IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String)
    }

    // Remotes charging from the Mac can advertise a second, wired
    // consumer collection. Keep the paired Bluetooth interface in control.
    static func buttonProduct(vendor: Int?, product: Int?, page: Int?, usage: Int?, transport: String?) -> Int? {
        guard let vendor, RemoteReport.vendors.contains(vendor),
              let product, RemoteReport.products.contains(product),
              page == 0x0C, usage == 1, transport?.uppercased() != "USB" else { return nil }
        return product
    }

    func start(capture: Bool) {
        stop()
        capturing = capture
        recovery.start()
        observe()
    }

    func voiceReleased() {
        if report.releaseSiri() { onEdge(.siri, false) }
    }

    private func observe() {
        closeManager()
        guard !voiceSelection.products.isEmpty else { return }
        // With only microphone access, leave other models entirely alone.
        let manager = Self.makeManager(products: voiceSelection.products)
        self.manager = manager
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, result, sender, device in
            guard let ctx else { return }
            let reader = Unmanaged<RemoteReader>.fromOpaque(ctx).takeUnretainedValue()
            guard let current = reader.manager, sender == Unmanaged.passUnretained(current).toOpaque(),
                  reader.recovery.selected == nil else { return }
            if result != kIOReturnSuccess {
                reader.recovery.failed()
                reader.failed(result, product: RemoteReader.product(device))
            } else {
                reader.findDevice()
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, sender, device in
            guard let ctx else { return }
            let reader = Unmanaged<RemoteReader>.fromOpaque(ctx).takeUnretainedValue()
            guard let current = reader.manager, sender == Unmanaged.passUnretained(current).toOpaque() else { return }
            if reader.detach(device) { reader.disconnected() }
            // IOHID removes this device from its set only *after* our callback.
            reader.findDevice(excluding: device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), mode)
        let result = IOHIDManagerOpen(manager, 0)
        guard result == kIOReturnSuccess else {
            closeManager()
            recovery.failed()
            failed(result, product: nil)
            return
        }
        findDevice()
    }

    private func scheduleCheck() {
        timer?.invalidate()
        guard let interval = recovery.interval else { return }
        let next = Timer(fire: Date(timeIntervalSinceNow: interval), interval: 0, repeats: false) { [weak self] timer in
            guard let self, self.timer === timer else { return }
            self.check()
        }
        next.tolerance = interval * 0.1
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func check() {
        if let device = recovery.selected {
            let service = IOHIDDeviceGetService(device)
            if let manager, Self.devices(manager).contains(where: { $0 === device }),
               service == 0 || IORegistryEntryInPlane(service, kIOServicePlane) != 0 {
                scheduleCheck()
                return
            }
            if detach(device) { disconnected() }
        }
        // A manager's device set is cached. Rebuild the scoped observer when
        // idle to recover missed matches. Short retries reuse its current set.
        if manager == nil || recovery.interval == Recovery.watchdog { observe() }
        else { findDevice() }
    }

    private func findDevice(excluding removed: IOHIDDevice? = nil) {
        guard let manager, recovery.selected == nil else { return }
        let devices = voiceSelection.ordered(Self.devices(manager), product: Self.product)
        var error: (Int?, IOReturn)?
        let selected = recovery.acquire(devices, excluding: removed) { device in
            guard capturing else { return true }
            let status = IOHIDDeviceOpen(device, exclusive)
            if status != kIOReturnSuccess { error = (Self.product(device), status) }
            return status == kIOReturnSuccess
        }
        guard let selected else {
            if let error { failed(error.1, product: error.0) }
            else {
                if failure != nil { disconnected() }
                scheduleCheck()
            }
            return
        }
        failure = nil
        if capturing { listen(selected) }
        log.info("Remote button interface attached")
        scheduleCheck()
        onConnection(Self.product(selected), nil)
    }

    private func listen(_ device: IOHIDDevice) {
        guard let product = Self.product(device), let model = RemoteModel(rawValue: product) else { return }
        report = RemoteReport(model: model)
        let context = Unmanaged.passUnretained(self).toOpaque()
        if model.hasClickpad {
            IOHIDDeviceRegisterInputValueCallback(device, { ctx, status, sender, value in
                guard let ctx, status == kIOReturnSuccess else { return }
                let reader = Unmanaged<RemoteReader>.fromOpaque(ctx).takeUnretainedValue()
                guard let current = reader.recovery.selected, reader.capturing,
                      sender == Unmanaged.passUnretained(current).toOpaque(),
                      (1...MemoryLayout<CFIndex>.size).contains(IOHIDValueGetLength(value)) else { return }
                let element = IOHIDValueGetElement(value)
                reader.report.acceptValue(page: IOHIDElementGetUsagePage(element),
                                          usage: IOHIDElementGetUsage(element),
                                          value: IOHIDValueGetIntegerValue(value), edge: reader.onEdge)
            }, context)
        }
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 512, { ctx, status, sender, _, id, data, count in
            guard let ctx else { return }
            let reader = Unmanaged<RemoteReader>.fromOpaque(ctx).takeUnretainedValue()
            guard let current = reader.recovery.selected, reader.capturing,
                  sender == Unmanaged.passUnretained(current).toOpaque() else { return }
            guard status == kIOReturnSuccess else {
                let product = RemoteReader.product(current)
                _ = reader.detach(current)
                reader.recovery.failed()
                reader.failed(status, product: product)
                return
            }
            guard (1...512).contains(count) else { return }
            let bytes = UnsafeBufferPointer(start: data, count: count)
            reader.report.accept(bytes, id: id, edge: reader.onEdge)
        }, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), mode)
    }

    private func failed(_ status: IOReturn, product: Int?) {
        scheduleCheck()
        guard failure?.code != status || failure?.product != product else { return }
        failure = (product, status)
        log.error("Remote interface unavailable (IOReturn \(status, privacy: .public)). Retrying")
        onConnection(product, status)
    }

    private func disconnected() {
        log.info("Remote button interface removed")
        failure = nil
        onConnection(nil, nil)
    }

    private func detach(_ device: IOHIDDevice) -> Bool {
        guard recovery.remove(device) else { return false }
        if capturing {
            // IOHID keys callback registrations by the original context.
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(device, buffer, 512, nil, context)
            IOHIDDeviceRegisterInputValueCallback(device, nil, context)
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), mode)
            IOHIDDeviceClose(device, 0)
        }
        report = RemoteReport()
        return true
    }

    private func closeManager() {
        if let manager {
            self.manager = nil
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), mode)
            IOHIDManagerClose(manager, 0)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let device = recovery.selected { _ = detach(device) }
        recovery.stop()
        closeManager()
        failure = nil
        capturing = false
    }

    deinit {
        stop()
        buffer.deallocate()
    }
}
