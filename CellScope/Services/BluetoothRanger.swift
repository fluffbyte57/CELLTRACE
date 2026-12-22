import CoreBluetooth
import Foundation
import Observation

/// Listens for Bluetooth advertisements while its screen is open and tracks their strength.
/// Nothing is stored except calibrations you make, and no device is connected to.
@MainActor
@Observable
final class BluetoothRanger: NSObject {
    struct Device: Identifiable, Hashable {
        let id: UUID
        var name: String?
        var signal = SignalSmoother()
        var txPower: Double?
        var lastSeen = Date.now
    }

    enum Status { case starting, scanning, off, denied, unsupported }

    private(set) var status = Status.starting
    private(set) var devices: [Device] = []
    private(set) var calibrations: [String: Double]

    /// Every raw reading, for direction finding.
    @ObservationIgnored var onSignal: ((UUID, Double) -> Void)?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var heard: [UUID: Device] = [:]
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private let calibrationKey = "bluetoothCalibrations"

    override init() {
        calibrations = UserDefaults.standard.dictionary(forKey: calibrationKey) as? [String: Double] ?? [:]
        super.init()
    }

    /// Creating the manager is what makes iOS ask for permission, so it waits until the screen opens.
    func start() {
        if let central { handle(central.state) } else { central = CBCentralManager(delegate: self, queue: .main) }
        refresh?.cancel()
        // Advertisements can arrive dozens of times a second; the list is redrawn once a second.
        refresh = Task { [weak self] in
            while !Task.isCancelled {
                self?.publish()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        refresh?.cancel()
        if central?.state == .poweredOn { central?.stopScan() }
        heard = [:]
        devices = []
    }

    func model(for d: Device, _ surroundings: BluetoothDistance.Surroundings) -> BluetoothDistance {
        if let c = calibrations[d.id.uuidString] { return .init(atOneMetre: c, isCalibrated: true, surroundings: surroundings) }
        return .init(atOneMetre: d.txPower.map(BluetoothDistance.reference) ?? BluetoothDistance.typicalAtOneMetre, surroundings: surroundings)
    }

    /// Call with the device one metre away. Passing nil removes the calibration.
    func calibrate(_ id: UUID, atOneMetre: Double?) {
        calibrations[id.uuidString] = atOneMetre
        UserDefaults.standard.set(calibrations, forKey: calibrationKey)
    }

    private func publish() {
        heard = heard.filter { $0.value.lastSeen.timeIntervalSinceNow > -15 }
        devices = heard.values.sorted { ($0.signal.value ?? -200, $0.id.uuidString) > ($1.signal.value ?? -200, $1.id.uuidString) }
    }

    private func handle(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            status = .scanning
            central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        case .poweredOff: status = .off
        case .unauthorized: status = .denied
        case .unsupported: status = .unsupported
        default: status = .starting
        }
    }

    private func hear(_ id: UUID, name: String?, rssi: Double, txPower: Double?) {
        // 127 is how Core Bluetooth says "no reading".
        guard rssi < 20, rssi > -120 else { return }
        var d = heard[id] ?? Device(id: id)
        d.name = name ?? d.name
        d.txPower = txPower ?? d.txPower
        d.signal.add(rssi)
        d.lastSeen = .now
        heard[id] = d
        onSignal?(id, rssi)
    }
}

/// What CellScope Link broadcasts, so an Android phone running it can be found by direction.
private let androidLinkBeacon = CBUUID(string: "6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE001")

extension BluetoothRanger: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated { handle(state) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier, rssi = RSSI.doubleValue
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = services.contains(androidLinkBeacon) ? "Your Android phone" : advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let tx = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.doubleValue
        MainActor.assumeIsolated { hear(id, name: name, rssi: rssi, txPower: tx) }
    }
}
