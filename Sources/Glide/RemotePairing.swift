import CoreBluetooth
import Foundation
import GlideCore

/// A short, foreground-only pairing attempt. The normal button reader owns
/// ongoing connections. A BLE link alone never indicates a working remote.
final class RemotePairing: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Phase: Equatable {
        case ready, preparing, scanning, finished, bluetoothOff, denied, unavailable, settings
        case connecting(RemoteModel), waitingForButtons(RemoteModel)
        case connectionFailed(RemoteModel), noButtons(RemoteModel)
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
            case .connecting(let model): (12, .connectionFailed(model))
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

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var nearby: [Candidate] = []
    @Published private(set) var wired: WiredRemote?
    private(set) var selected: RemoteAdvertisement?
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
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            start(.scanning)
        case .unknown: break
        case .resetting: stop(.unavailable)
        case .poweredOff: stop(.bluetoothOff)
        case .unauthorized: stop(.denied)
        default: stop(.unavailable)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, phase == .scanning else { return }
        let id = peripheral.identifier
        let index = nearby.firstIndex { $0.id == id }
        let previous = index.map { nearby[$0] }
        guard let candidate = Candidate(id: id,
                                        data: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
                                        connectable: (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue,
                                        previous: previous), candidate != previous else { return }
        devices[id] = peripheral
        if let index { nearby[index] = candidate }
        else { nearby.append(candidate) }
    }

    func connect(_ id: UUID) {
        guard phase.canSelect, let central, central.state == .poweredOn,
              let peripheral = devices[id],
              let ad = nearby.first(where: { $0.id == id && $0.canConnect })?.advertisement else { return }
        if central.isScanning { central.stopScan() }
        pending = peripheral
        selected = ad
        start(.connecting(ad.model))
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === pending, case .connecting(let model) = phase else { return }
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
        if let result = phase.failure(error) { stop(result) }
    }

    private func start(_ step: Phase) {
        deadline?.cancel()
        phase = step
        guard let timeout = step.timeout else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == step else { return }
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
        if central?.isScanning == true { central?.stopScan() }
        pending?.delegate = nil
        if let pending, central?.state == .poweredOn { central?.cancelPeripheralConnection(pending) }
        pending = nil
        devices.removeAll()
        nearby.removeAll()
        central = nil
        phase = next
    }
}
