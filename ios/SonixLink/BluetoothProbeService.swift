import CoreBluetooth
import Foundation

enum BluetoothProbeResult {
    case permissionDenied
    case poweredOff
    case unsupported
    case notReady
    case noServiceFound
    case serviceFound(characteristics: Int)
    case connectionFailed

    var message: String {
        switch self {
        case .permissionDenied:
            return L10n.string("Allow Bluetooth access in Settings, then try again.")
        case .poweredOff:
            return L10n.string("Turn on Bluetooth, then try again.")
        case .unsupported:
            return L10n.string("This device does not support Bluetooth LE.")
        case .notReady:
            return L10n.string("Bluetooth is not ready. Try again in a moment.")
        case .noServiceFound:
            return L10n.string("No SonixLink BLE GATT service was found. The current player firmware exposes RFCOMM, not GATT.")
        case .serviceFound(let characteristics):
            return L10n.format("Found the SonixLink BLE service with %d characteristic(s), but GATT data transport is not implemented yet.", characteristics)
        case .connectionFailed:
            return L10n.string("A SonixLink BLE service was found, but the GATT probe could not complete.")
        }
    }
}

/// Diagnostic-only BLE probe. The player currently advertises an RFCOMM
/// service, not this GATT service, and the app has no GATT data protocol yet.
final class BluetoothProbeService: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "8d6e3a52-4c1f-4b7e-9a2d-5f0c7e1b3a90")

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var completion: ((BluetoothProbeResult) -> Void)?
    private var timeoutWorkItem: DispatchWorkItem?
    private var scanStarted = false

    func probe(completion: @escaping (BluetoothProbeResult) -> Void) {
        stop()
        self.completion = completion
        scanStarted = false

        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )

        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.completion != nil else { return }
            let result: BluetoothProbeResult
            if !self.scanStarted {
                result = .notReady
            } else {
                result = self.peripheral == nil ? .noServiceFound : .connectionFailed
            }
            self.finish(result)
        }
        timeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    func stop() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        central?.stopScan()
        if let peripheral, peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(peripheral)
        }
        central = nil
        peripheral = nil
        completion = nil
        scanStarted = false
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard completion != nil else { return }

        switch central.state {
        case .poweredOn:
            guard !scanStarted else { return }
            scanStarted = true
            central.scanForPeripherals(
                withServices: [Self.serviceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        case .poweredOff:
            finish(.poweredOff)
        case .unauthorized:
            finish(.permissionDenied)
        case .unsupported:
            finish(.unsupported)
        case .resetting, .unknown:
            break
        @unknown default:
            finish(.notReady)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard completion != nil, self.peripheral == nil else { return }
        self.peripheral = peripheral
        central.stopScan()
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        finish(.connectionFailed)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil,
              let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            finish(.connectionFailed)
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard error == nil else {
            finish(.connectionFailed)
            return
        }
        finish(.serviceFound(characteristics: service.characteristics?.count ?? 0))
    }

    private func finish(_ result: BluetoothProbeResult) {
        guard let completion else { return }
        self.completion = nil
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        central?.stopScan()
        if let peripheral, peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(peripheral)
        }
        self.peripheral = nil
        scanStarted = false
        completion(result)
    }
}
