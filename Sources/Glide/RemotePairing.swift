import CoreBluetooth
import Foundation
import GlideCore
import OSLog

/// A short, foreground-only pairing attempt. The normal button reader owns
/// ongoing connections. A BLE link alone never indicates a working remote.
final class RemotePairing: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Phase: Equatable {
        case ready, preparing, scanning, finished, bluetoothOff, denied, unavailable, settings
        case connecting(RemoteModel), waitingForButtons(RemoteModel)
        case connectionTimedOut(RemoteModel), connectionFailed(RemoteModel), noButtons(RemoteModel)
        case pairingRemoved(RemoteModel), disconnected(RemoteModel)

        var canSelect: Bool { self == .scanning || self == .finished }

        func failure(_ error: Error?) -> Phase? {
            switch self {
            case .connecting(let model), .waitingForButtons(let model):
                if (error as? CBError)?.code == .peerRemovedPairingInformation {
                    return .pairingRemoved(model)
                }
                return self == .connecting(model) ? .connectionFailed(model) : .disconnected(model)
            default: return nil
            }
        }

        var timeout: (seconds: TimeInterval, result: Phase)? {
            switch self {
            case .scanning: (45, .finished)
            case .connecting(let model): (30, .connectionTimedOut(model))
            case .waitingForButtons(let model): (25, .noButtons(model))
            default: nil
            }
        }
    }

    struct Candidate: Identifiable, Equatable {
        let id: UUID
        let advertisement: RemoteAdvertisement
        let canConnect: Bool

        // A scan response can follow the initial advertisement. Only merge
        // fields with the same identified peripheral during this search.
        init?(id: UUID, data: Data?, connectable: Bool?, previous: Candidate?) {
            let prior = previous?.id == id ? previous : nil
            let record: RemoteAdvertisement
            if let data {
                guard let ad = RemoteAdvertisement(manufacturerData: data) else { return nil }
                record = ad
            } else if let prior {
                record = prior.advertisement
            } else { return nil }
            self.id = id
            advertisement = record
            canConnect = connectable ?? (prior?.advertisement == record && prior?.canConnect == true)
        }
    }

    // A clickpad remote can change its CoreBluetooth identifier between holds.
    // Retain sightings only for this search. A scan response without a pairing
    // record can complete a recent sighting, but cannot keep it alive.
    struct Scan {
        private static let lifetime: Duration = .seconds(5)
        private(set) var candidates: [Candidate] = []
        private var seen: [UUID: ContinuousClock.Instant] = [:]
        private(set) var retryTarget: Candidate?

        mutating func expire(at now: ContinuousClock.Instant) {
            seen = seen.filter { $0.value.duration(to: now) < Self.lifetime }
            candidates.removeAll { seen[$0.id] == nil }
        }

        mutating func observe(id: UUID, data: Data?, connectable: Bool?,
                              at now: ContinuousClock.Instant) -> Candidate? {
            let recent = seen[id].map { $0.duration(to: now) < Self.lifetime } ?? false
            let previous = recent ? candidates.first { $0.id == id } : nil
            guard let next = Candidate(id: id, data: data, connectable: connectable, previous: previous) else {
                return nil
            }
            if let retryTarget, !retryTarget.advertisement.hasSamePairingIdentity(as: next.advertisement) {
                return nil
            }
            if data != nil { seen[id] = now }
            if next == previous { return next }
            if let index = candidates.firstIndex(where: {
                $0.id == id || $0.advertisement.hasSamePairingIdentity(as: next.advertisement)
            }) {
                let old = candidates[index]
                if old.id != id { seen[old.id] = nil }
                candidates[index] = next
            } else {
                candidates.append(next)
            }
            return next
        }

        mutating func select(_ id: UUID, at now: ContinuousClock.Instant) -> Candidate? {
            expire(at: now)
            guard let candidate = candidates.first(where: { $0.id == id && $0.canConnect }) else { return nil }
            self = Scan()
            if candidate.advertisement.addressSuffix != nil { retryTarget = candidate }
            return candidate
        }

        mutating func acceptReplacement(_ candidate: Candidate) -> Bool {
            guard let target = retryTarget, candidate.canConnect, target.id != candidate.id,
                  target.advertisement.hasSamePairingIdentity(as: candidate.advertisement) else { return false }
            self = Scan()
            return true
        }
    }

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var nearby: [Candidate] = []
    @Published private(set) var wired: WiredRemote?
    @Published private(set) var repeatHold = false
    private(set) var selected: RemoteAdvertisement?
    private var scan = Scan()
    private var expiry: Timer?
    private var holdPrompt: DispatchWorkItem?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Glide", category: "Pairing")
    private var central: CBCentralManager?
    private var devices: [UUID: CBPeripheral] = [:]
    private var pending: CBPeripheral?
    private var deadline: DispatchWorkItem?
    private let batteryService = CBUUID(string: "180F")
    private let batteryLevel = CBUUID(string: "2A19")
    private let informationService = CBUUID(string: "180A")
    private let productID = CBUUID(string: "2A50")

    func checkCable() {
        if let remote = RemoteReader.wiredRemote() { wired = remote }
    }

    func openSettings() {
        expireResults()
        // Hand the radio to macOS while preserving an unambiguous address hint.
        if selected == nil, nearby.count == 1, let candidate = nearby.first,
           wired == nil || wired?.model == candidate.advertisement.model {
            selected = candidate.advertisement
        }
        stop(.settings)
    }

    func search() {
        stop()
        checkCable()
        selected = nil
        phase = .preparing
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .poweredOn:
            guard phase == .preparing else { return }
            // Allow the full search interval after the permission dialog.
            // The remote can start advertising its pairing record mid-scan.
            beginScan(central)
            start(.scanning)
        case .unknown: break
        case .resetting: stop(.unavailable)
        case .poweredOff: stop(.bluetoothOff)
        case .unauthorized: stop(.denied)
        default: stop(.unavailable)
        }
    }

    private func beginScan(_ central: CBCentralManager) {
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func expireResults() {
        guard phase.canSelect else { return }
        scan.expire(at: .now)
        syncResults()
        if phase == .finished && nearby.isEmpty { stop(.finished) }
    }

    private func syncResults() {
        if nearby != scan.candidates {
            nearby = scan.candidates
            devices = devices.filter { id, _ in nearby.contains { $0.id == id } }
        }
        if nearby.isEmpty {
            expiry?.invalidate()
            expiry = nil
        } else if expiry == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.expireResults() }
            expiry = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, phase == .scanning || scan.retryTarget != nil else { return }
        let id = peripheral.identifier
        let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        guard let candidate = scan.observe(id: id, data: data, connectable: connectable, at: .now) else { return }
        if phase == .scanning {
            devices[id] = peripheral
            syncResults()
        } else if case .connecting = phase, let old = pending, old.state != .connected,
                  scan.acceptReplacement(candidate) {
            // Replace the obsolete request once, without extending its deadline.
            // Ignore all late callbacks for the retired peripheral.
            pending = peripheral
            endSearch()
            central.cancelPeripheralConnection(old)
            central.connect(peripheral)
            log.notice("Retrying the selected remote after its Bluetooth identifier changed")
        }
    }

    func connect(_ id: UUID) {
        guard phase.canSelect, let central, central.state == .poweredOn, let peripheral = devices[id] else { return }
        guard let candidate = scan.select(id, at: .now) else { expireResults(); return }
        let ad = candidate.advertisement
        syncResults()
        pending = peripheral
        selected = ad
        start(.connecting(ad.model))
        central.connect(peripheral)
        log.notice("Requested a Bluetooth connection to \(ad.model.modelNumber, privacy: .public)")
        if scan.retryTarget != nil {
            if !central.isScanning { beginScan(central) }
            let prompt = DispatchWorkItem { [weak self] in
                guard let self, self.scan.retryTarget != nil else { return }
                self.repeatHold = true
            }
            holdPrompt = prompt
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: prompt)
        } else {
            endSearch()
        }
    }

    private func endSearch() {
        holdPrompt?.cancel()
        holdPrompt = nil
        repeatHold = false
        expiry?.invalidate()
        expiry = nil
        if central?.isScanning == true { central?.stopScan() }
        scan = Scan()
        devices.removeAll()
        nearby.removeAll()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === pending, case .connecting(let model) = phase else { return }
        endSearch()
        log.notice("Bluetooth connected, waiting for the button interface")
        start(.waitingForButtons(model))
        // Reading the standard product and battery characteristics gives macOS a chance
        // to ask for pairing if the remote requires an encrypted link.
        peripheral.delegate = self
        peripheral.discoverServices([informationService, batteryService])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === pending, error == nil else { return }
        for service in peripheral.services ?? [] {
            if service.uuid == batteryService {
                peripheral.discoverCharacteristics([batteryLevel], for: service)
            } else if service.uuid == informationService {
                peripheral.discoverCharacteristics([productID], for: service)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === pending, error == nil else { return }
        for item in service.characteristics ?? [] where item.properties.contains(.read) {
            if (service.uuid == batteryService && item.uuid == batteryLevel) ||
                (service.uuid == informationService && item.uuid == productID) {
                peripheral.readValue(for: item)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        failed(central, peripheral, error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        failed(central, peripheral, error)
    }

    private func failed(_ manager: CBCentralManager, _ peripheral: CBPeripheral, _ error: Error?) {
        guard manager === central, peripheral === pending else { return }
        if let result = phase.failure(error) {
            let code = (error as? CBError)?.code.rawValue ?? -1
            log.notice("Bluetooth connection ended, CoreBluetooth error code \(code, privacy: .public)")
            stop(result)
        }
    }

    private func start(_ step: Phase) {
        deadline?.cancel()
        phase = step
        guard let timeout = step.timeout else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == step else { return }
            if case .connecting = step { self.log.notice("Glide timed out waiting for the Bluetooth link") }
            if step == .scanning { self.expireResults() }
            if step == .scanning, !self.nearby.isEmpty {
                // A match in the last second still deserves a Connect button.
                self.central?.stopScan()
                self.phase = .finished
            } else {
                self.stop(timeout.result)
            }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout.seconds, execute: work)
    }

    func stop(_ next: Phase = .ready) {
        deadline?.cancel()
        deadline = nil
        central?.delegate = nil
        endSearch()
        pending?.delegate = nil
        if let pending, central?.state == .poweredOn { central?.cancelPeripheralConnection(pending) }
        pending = nil
        central = nil
        phase = next
    }
}
