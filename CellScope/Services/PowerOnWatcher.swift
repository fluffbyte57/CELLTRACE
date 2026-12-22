import CoreBluetooth
import CryptoKit
import Foundation
import UIKit

/// Listens for CellScope Link's Bluetooth ID, also while CellScope is closed: iOS keeps the scan running and
/// wakes the app when it hears the ID. It then connects briefly and reads one encrypted report.
/// It cannot hear a phone out of Bluetooth range, and iOS stops it if the user force-quits CellScope.
@MainActor
final class PowerOnWatcher: NSObject {
    static let service = CBUUID(string: "6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE001")
    private static let hello = CBUUID(string: "6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE002")
    private static let ask = CBUUID(string: "6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE003")
    private static let answer = CBUUID(string: "6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE004")

    var onAnswer: ((String) async -> Void)?
    private var central: CBCentralManager?
    private var key: SymmetricKey?
    private var target: CBPeripheral?
    private var greeting = Data(), asked = Data()
    private var tried: [UUID: Date] = [:]
    private var timeout: Task<Void, Never>?
    private var background = UIBackgroundTaskIdentifier.invalid

    /// Has to run at every launch, including ones made by iOS in the background, or the restored scan is lost.
    func start(code: String) {
        stop()
        key = try? LinkCrypto.key(code: code)
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "cellscope.power-on"])
    }

    func stop() {
        finish(retry: false)
        if central?.state == .poweredOn { central?.stopScan() }
        central = nil
        key = nil
        tried = [:]
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { return }
        // Stopping first makes iOS report phones it has already seen in this scan.
        central.stopScan()
        central.scanForPeripherals(withServices: [Self.service])
    }

    private func found(_ p: CBPeripheral) {
        guard target == nil, key != nil, (tried[p.identifier] ?? .distantPast).timeIntervalSinceNow < -30 else { return }
        target = p
        tried[p.identifier] = .now
        p.delegate = self
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.finish(retry: true) }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { self?.finish(retry: true) }
        }
        central?.connect(p)
    }

    private func finish(retry: Bool) {
        timeout?.cancel()
        timeout = nil
        if let target { central?.cancelPeripheralConnection(target) }
        target = nil
        (greeting, asked) = (Data(), Data())
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
        guard retry else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(35))
            self?.scan()
        }
    }

    private func received(_ data: Data, from id: CBUUID, _ p: CBPeripheral, _ all: [CBCharacteristic]) {
        guard p == target, let key else { return }
        if id == Self.hello, data.count == LinkCrypto.hello, let c = all.first(where: { $0.uuid == Self.ask }) {
            guard let box = try? LinkCrypto.ask("brief", key: key, hello: data) else { return finish(retry: false) }
            (greeting, asked) = (data, box)
            p.writeValue(box, for: c, type: .withResponse)
        } else if id == Self.answer {
            // A phone with another pairing code fails here.
            guard let text = try? LinkCrypto.answer(data, key: key, hello: greeting, ask: asked) else { return finish(retry: true) }
            Task {
                await onAnswer?(text)
                finish(retry: false)
            }
        }
    }
}

// The queue is the main one, so Core Bluetooth calls these on the main thread.
extension PowerOnWatcher: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState state: [String: Any]) {
        let old = state[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        // A half-finished exchange cannot be resumed, so it is dropped and the scan finds the phone again.
        for p in old { central.cancelPeripheralConnection(p) }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated { scan() }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated { found(p) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([CBUUID(string: "6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE001")])
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if p == target { finish(retry: true) } }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if p == target { finish(retry: true) } }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let s = p.services?.first(where: { $0.uuid == Self.service }) else { return finish(retry: true) }
            p.discoverCharacteristics([Self.hello, Self.ask, Self.answer], for: s)
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard let c = service.characteristics?.first(where: { $0.uuid == Self.hello }) else { return finish(retry: true) }
            p.readValue(for: c)
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil, let data = c.value else { return finish(retry: true) }
            received(data, from: c.uuid, p, c.service?.characteristics ?? [])
        }
    }

    /// The Android side confirms the write only once its answer is ready.
    nonisolated func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil, let a = c.service?.characteristics?.first(where: { $0.uuid == Self.answer }) else { return finish(retry: true) }
            p.readValue(for: a)
        }
    }
}
