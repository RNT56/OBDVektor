import Foundation
import Combine
@preconcurrency import CoreBluetooth

public struct BluetoothLEAdapter: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let signal: Int
}

/// UART services used by common ELM BLE bridges. Characteristics are validated
/// after connection before any adapter command can be sent.
private struct BLEUARTProfile {
    let service: CBUUID
    let receive: CBUUID
    let transmit: CBUUID

    static let supported: [BLEUARTProfile] = [
        .init(service: CBUUID(string: "FFF0"), receive: CBUUID(string: "FFF1"), transmit: CBUUID(string: "FFF2")),
        .init(service: CBUUID(string: "FFE0"), receive: CBUUID(string: "FFE1"), transmit: CBUUID(string: "FFE1")),
        .init(service: CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"),
              receive: CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"),
              transmit: CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"))
    ]
}

public enum BluetoothLEError: LocalizedError, Sendable {
    case unavailable(String)
    case notFound
    case incompatible
    case timedOut
    case disconnected
    case busy
    case invalidCommand
    case responseTooLarge

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): return L10n.text(reason)
        case .notFound: return L10n.text("The selected adapter is no longer available. Scan again.")
        case .incompatible: return L10n.text("This device does not expose a supported ELM UART service.")
        case .timedOut: return L10n.text("The Bluetooth adapter did not respond in time. Reconnect to retry.")
        case .disconnected: return L10n.text("The Bluetooth adapter disconnected.")
        case .busy: return L10n.text("The Bluetooth adapter is already handling a request.")
        case .invalidCommand: return L10n.text("The adapter command is invalid.")
        case .responseTooLarge: return L10n.text("The adapter response exceeded the receive limit.")
        }
    }
}

private func bluetoothStateMessage(_ state: CBManagerState) -> String {
    switch state {
    case .poweredOn: return "Ready to scan"
    case .poweredOff: return "Turn on Bluetooth to find your adapter."
    case .unauthorized: return "Allow Bluetooth access for OBDVektor in System Settings."
    case .unsupported: return "Bluetooth LE is unavailable on this Mac."
    case .resetting: return "Bluetooth is restarting. Try again shortly."
    case .unknown: return "Checking Bluetooth…"
    @unknown default: return "Bluetooth is unavailable."
    }
}

/// Constructing discovery does not create a central manager or request access.
/// Only an intentional scan begins Bluetooth activity.
@MainActor
public final class BluetoothLEDiscovery: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate {
    @Published public private(set) var adapters: [BluetoothLEAdapter] = []
    @Published public private(set) var isScanning = false
    @Published public private(set) var status = "Scan for your Bluetooth adapter"
    private var central: CBCentralManager?
    private var scanRequested = false
    private var scanDeadline: Task<Void, Never>?

    public override init() { super.init() }

    public func scan() {
        stop()
        adapters = []
        scanRequested = true
        status = "Checking Bluetooth…"
        if let central {
            beginScan(central)
        } else {
            central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    public func stop() {
        scanRequested = false
        central?.stopScan()
        scanDeadline?.cancel()
        scanDeadline = nil
        isScanning = false
    }

    private func beginScan(_ central: CBCentralManager) {
        guard scanRequested else { return }
        status = bluetoothStateMessage(central.state)
        guard central.state == .poweredOn else { return }
        isScanning = true
        status = "Looking for adapters…"
        // Some ELM bridges omit service UUIDs from their advertisement.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self else { return }
            self.stop()
            self.status = self.adapters.isEmpty ? "No adapters found. Check that yours is powered on." : "Select an adapter to connect"
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            beginScan(central)
        } else {
            isScanning = false
            status = bluetoothStateMessage(central.state)
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isScanning else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "Bluetooth adapter"
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let knownService = BLEUARTProfile.supported.contains { services.contains($0.service) }
        let likelyAdapter = ["obd", "elm", "vgate", "vlink", "veepeak", "icar"].contains { name.lowercased().contains($0) }
        guard knownService || likelyAdapter else { return }
        let adapter = BluetoothLEAdapter(id: peripheral.identifier, name: name, signal: RSSI.intValue)
        if let index = adapters.firstIndex(where: { $0.id == adapter.id }) {
            adapters[index] = adapter
        } else if adapters.count < 64 {
            adapters.append(adapter)
        }
        adapters.sort { $0.signal > $1.signal }
    }
}

/// All CoreBluetooth state and delegate callbacks are confined to `queue`.
/// A timeout closes the connection so delayed bytes cannot satisfy a later request.
public final class BluetoothLETransport: NSObject, ELMTransport, @unchecked Sendable {
    public let adapterID: UUID
    private let authorization: AccessAuthorization?
    private let queue = DispatchQueue(label: "app.vector.bluetooth-uart")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var receiver: CBCharacteristic?
    private var transmitter: CBCharacteristic?
    private var profile: BLEUARTProfile?
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var responseContinuation: CheckedContinuation<String, Error>?
    private var openID: UUID?
    private var responseID: UUID?
    private var cancelledRequests: Set<UUID> = []
    private var deadline: DispatchWorkItem?
    private var buffer = Data()
    private var chunks: [Data] = []
    private var awaitingWrite = false
    private var completedResponse: String?
    private var ready = false

    public init(adapterID: UUID, authorization: AccessAuthorization? = nil) {
        self.adapterID = adapterID
        self.authorization = authorization
        super.init()
    }

    public func open() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    if self.cancelledRequests.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    guard self.openContinuation == nil, !self.ready else {
                        continuation.resume(throwing: BluetoothLEError.busy)
                        return
                    }
                    self.openID = id
                    self.openContinuation = continuation
                    self.armTimeout(seconds: 15)
                    self.central = CBCentralManager(delegate: self, queue: self.queue,
                                                    options: [CBCentralManagerOptionShowPowerAlertKey: false])
                }
            }
        } onCancel: { self.cancel(id) }
    }

    public func exchange(_ command: String, timeout: Duration) async throws -> String {
        try await AdapterCommandPolicy.authorize(command, with: authorization)
        let bytes = Array(command.utf8)
        guard !bytes.isEmpty, bytes.count <= 128, bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else {
            throw BluetoothLEError.invalidCommand
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if self.cancelledRequests.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    guard self.ready, let peripheral = self.peripheral, let transmitter = self.transmitter else {
                        continuation.resume(throwing: BluetoothLEError.disconnected)
                        return
                    }
                    guard self.responseContinuation == nil else {
                        continuation.resume(throwing: BluetoothLEError.busy)
                        return
                    }
                    self.responseID = id
                    self.responseContinuation = continuation
                    self.completedResponse = nil
                    self.buffer.removeAll(keepingCapacity: true)
                    let parts = timeout.components
                    let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
                    self.armTimeout(seconds: max(0.05, min(seconds, 30)))
                    let type: CBCharacteristicWriteType = transmitter.properties.contains(.write) ? .withResponse : .withoutResponse
                    let limit = max(1, peripheral.maximumWriteValueLength(for: type))
                    let data = Data((command + "\r").utf8)
                    self.chunks = stride(from: 0, to: data.count, by: limit).map { offset in
                        data.subdata(in: offset..<min(offset + limit, data.count))
                    }
                    self.pumpWrites()
                }
            }
        } onCancel: { self.cancel(id) }
    }

    public func close() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.terminate(BluetoothLEError.disconnected)
                continuation.resume()
            }
        }
    }

    private func cancel(_ id: UUID) {
        queue.async {
            if self.openID == id || self.responseID == id {
                self.terminate(CancellationError())
            } else {
                // Cancellation may arrive before the operation reaches this queue.
                if self.cancelledRequests.count > 32 { self.cancelledRequests.removeAll() }
                self.cancelledRequests.insert(id)
            }
        }
    }

    private func armTimeout(seconds: Double) {
        deadline?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.terminate(BluetoothLEError.timedOut) }
        deadline = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func terminate(_ error: Error) {
        deadline?.cancel()
        deadline = nil
        ready = false
        central?.stopScan()
        peripheral?.delegate = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        central?.delegate = nil
        central = nil
        peripheral = nil
        receiver = nil
        transmitter = nil
        profile = nil
        chunks.removeAll()
        buffer.removeAll()
        awaitingWrite = false
        completedResponse = nil
        let opening = openContinuation
        let response = responseContinuation
        openContinuation = nil
        responseContinuation = nil
        openID = nil
        responseID = nil
        opening?.resume(throwing: error)
        response?.resume(throwing: error)
    }

    private func pumpWrites() {
        guard !awaitingWrite, let peripheral, let transmitter, responseContinuation != nil else { return }
        let type: CBCharacteristicWriteType = transmitter.properties.contains(.write) ? .withResponse : .withoutResponse
        while !chunks.isEmpty {
            if type == .withoutResponse && !peripheral.canSendWriteWithoutResponse { return }
            let chunk = chunks.removeFirst()
            awaitingWrite = type == .withResponse
            peripheral.writeValue(chunk, for: transmitter, type: type)
            if awaitingWrite { return }
        }
        finishResponseIfReady()
    }

    private func finishResponseIfReady() {
        guard !awaitingWrite, chunks.isEmpty, let result = completedResponse else { return }
        deadline?.cancel()
        deadline = nil
        let continuation = responseContinuation
        responseContinuation = nil
        responseID = nil
        completedResponse = nil
        buffer.removeAll(keepingCapacity: true)
        continuation?.resume(returning: result)
    }
}

extension BluetoothLETransport: CBCentralManagerDelegate, CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        guard central.state == .poweredOn else {
            if central.state != .unknown && central.state != .resetting {
                terminate(BluetoothLEError.unavailable(bluetoothStateMessage(central.state)))
            }
            return
        }
        guard openContinuation != nil else { return }
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [adapterID]).first else {
            terminate(BluetoothLEError.notFound)
            return
        }
        self.peripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === self.peripheral else { return }
        peripheral.discoverServices(BLEUARTProfile.supported.map(\.service))
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === self.central else { return }
        terminate(error ?? BluetoothLEError.disconnected)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === self.central else { return }
        terminate(error ?? BluetoothLEError.disconnected)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        if let error { terminate(error); return }
        for candidate in BLEUARTProfile.supported {
            if let service = peripheral.services?.first(where: { $0.uuid == candidate.service }) {
                profile = candidate
                peripheral.discoverCharacteristics(Array(Set([candidate.receive, candidate.transmit])), for: service)
                return
            }
        }
        terminate(BluetoothLEError.incompatible)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral, let profile, service.uuid == profile.service else { return }
        if let error { terminate(error); return }
        guard let receiver = service.characteristics?.first(where: { $0.uuid == profile.receive }),
              let transmitter = service.characteristics?.first(where: { $0.uuid == profile.transmit }),
              !receiver.properties.intersection([.notify, .indicate]).isEmpty,
              !transmitter.properties.intersection([.write, .writeWithoutResponse]).isEmpty else {
            terminate(BluetoothLEError.incompatible)
            return
        }
        self.receiver = receiver
        self.transmitter = transmitter
        peripheral.setNotifyValue(true, for: receiver)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === receiver else { return }
        if let error { terminate(error); return }
        guard characteristic.isNotifying else { terminate(BluetoothLEError.incompatible); return }
        ready = true
        deadline?.cancel()
        deadline = nil
        let continuation = openContinuation
        openContinuation = nil
        openID = nil
        continuation?.resume()
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === transmitter else { return }
        if let error { terminate(error); return }
        awaitingWrite = false
        pumpWrites()
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        pumpWrites()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === receiver else { return }
        if let error { terminate(error); return }
        guard responseContinuation != nil, completedResponse == nil, let data = characteristic.value else { return }
        guard buffer.count + data.count <= 65_536 else { terminate(BluetoothLEError.responseTooLarge); return }
        buffer.append(data)
        guard let prompt = buffer.firstIndex(of: 0x3E) else { return }
        completedResponse = String(decoding: buffer[..<prompt], as: UTF8.self)
        finishResponseIfReady()
    }
}
