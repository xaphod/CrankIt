//
//  SVSController.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import CoreBluetooth
import UIKit

extension Notification.Name {
    /// The SVS sub connected, disconnected or reported its volume. The object is the SVSController.
    static let svsChanged = Notification.Name("svsChanged")
}

/// Finds an SVS subwoofer over Bluetooth LE and keeps a connection to it while the app is in the foreground. Any
/// model the SVS app controls should do: they're recognized by the service they share, never by model. The first
/// one that answers is used. Main thread only.
class SVSController: NSObject {
    private static let service = CBUUID(string: "1FEE6ACF-A826-4E37-9635-4D8A01642C5D")
    /// Commands are written here, and replies come as its notifications.
    private static let commands = CBUUID(string: "6409D79D-CD28-479C-A639-92F9E1948B43")
    private static let deviceInfo = CBUUID(string: "180A")
    private static let serialNumber = CBUUID(string: "2A25")

    /// How long a sub gets to connect and report its volume.
    private let connectTimeout = 10.0
    private let searchInterval = 10.0
    private let keepAliveInterval = 30.0

    /// The sub's volume in dB. Only known while connected: a sub counts as connected once it has reported it.
    private(set) var volume: Double?
    var isConnected: Bool { return self.volume != nil }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var session: SVSSession?
    /// Devices that didn't work out, and when to give them another chance.
    private var skipped = [UUID: Date]()
    private var searchTimer: Timer?
    private var connectTimer: Timer?
    private var keepAliveTimer: Timer?
    private var keepAliveUnanswered = false
    private var isInBackground = false

    /// Asks for permission to use Bluetooth if the user hasn't been asked yet, then starts looking for a sub.
    func start() {
        guard self.central == nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(self.didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        // No "turn on Bluetooth" alert: most people using this app don't have an SVS sub.
        self.central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func setVolume(_ volume: Double) {
        guard self.isConnected, let session = self.session else { return }
        self.volume = volume
        session.setVolume(volume)
    }

    /// A sub accepts one connection at a time: leave it to other devices while we're not in use.
    @objc private func didEnterBackground() {
        self.isInBackground = true
        self.central?.stopScan()
        self.disconnect()
    }

    @objc private func willEnterForeground() {
        self.isInBackground = false
        self.skipped = [:]
        self.search()
    }

    // MARK: Searching

    private func search() {
        self.searchTimer?.invalidate()
        guard let central = self.central, central.state == .poweredOn, self.peripheral == nil, !self.isInBackground else { return }

        // A sub the SVS app on this phone is connected to doesn't advertise, but can be shared.
        if let connected = central.retrieveConnectedPeripherals(withServices: [SVSController.service]).first(where: self.shouldTry) {
            self.connect(to: connected)
            return
        }
        // Restarting the scan makes it report devices again that were skipped the last time.
        central.stopScan()
        central.scanForPeripherals(withServices: [SVSController.service])
        self.searchTimer = Timer.scheduledTimer(withTimeInterval: self.searchInterval, repeats: false) { [weak self] _ in
            self?.search()
        }
    }

    private func shouldTry(_ peripheral: CBPeripheral) -> Bool {
        guard let until = self.skipped[peripheral.identifier] else { return true }
        return until < Date()
    }

    // MARK: Connecting

    private func connect(to peripheral: CBPeripheral) {
        DLog("SVS connecting to \(peripheral.name ?? "unnamed sub")")
        self.searchTimer?.invalidate()
        self.central?.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        self.central?.connect(peripheral)
        self.connectTimer = Timer.scheduledTimer(withTimeInterval: self.connectTimeout, repeats: false) { [weak self] _ in
            self?.fail("connecting took too long")
        }
    }

    private func startSession(peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        guard self.session == nil else { return }
        let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        let session = SVSSession { [weak peripheral] data in
            peripheral?.writeValue(data, for: characteristic, type: writeType)
        }
        session.onVolume = { [weak self] volume in self?.volumeReported(volume) }
        session.onUnresponsive = { [weak self] in self?.fail("no answer") }
        self.session = session
        session.start()
    }

    private func volumeReported(_ volume: Double) {
        if !self.isConnected {
            DLog("SVS connected, volume = \(volume)")
            self.connectTimer?.invalidate()
            self.startKeepAlive()
        }
        self.volume = volume
        NotificationCenter.default.post(name: .svsChanged, object: self)
    }

    /// Some subs stop answering on a connection that's been idle for a minute or so. Reading a standard field keeps
    /// it alive, and unlike a command doesn't light up the sub's front panel.
    private func startKeepAlive() {
        self.keepAliveUnanswered = false
        self.keepAliveTimer = Timer.scheduledTimer(withTimeInterval: self.keepAliveInterval, repeats: true) { [weak self] _ in
            guard let self = self, let peripheral = self.peripheral else { return }
            let fields = peripheral.services?.first { $0.uuid == SVSController.deviceInfo }?.characteristics
            guard let field = fields?.first(where: { $0.uuid == SVSController.serialNumber && $0.properties.contains(.read) }) else { return }
            if self.keepAliveUnanswered {
                self.fail("keep-alive went unanswered")
                return
            }
            self.keepAliveUnanswered = true
            peripheral.readValue(for: field)
        }
    }

    /// Gives up on the current device. If it never worked, others get a turn before it's tried again.
    private func fail(_ reason: String) {
        guard let peripheral = self.peripheral else { return }
        DLog("SVS failed: \(reason)")
        if !self.isConnected {
            self.skipped[peripheral.identifier] = Date() + self.searchInterval
        }
        self.disconnect()
        self.search()
    }

    private func disconnect() {
        self.searchTimer?.invalidate()
        self.connectTimer?.invalidate()
        self.keepAliveTimer?.invalidate()
        self.session = nil
        if let peripheral = self.peripheral {
            self.peripheral = nil
            if self.central?.state == .poweredOn {
                self.central?.cancelPeripheralConnection(peripheral)
            }
        }
        if self.isConnected {
            self.volume = nil
            NotificationCenter.default.post(name: .svsChanged, object: self)
        }
    }
}

extension SVSController: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        DLog("SVS Bluetooth state = \(central.state.rawValue)")
        if central.state == .poweredOn {
            self.search()
        } else {
            self.disconnect() // Bluetooth is off, or we're not allowed to use it
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.peripheral == nil, self.shouldTry(peripheral) else { return }
        self.connect(to: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        peripheral.discoverServices([SVSController.service, SVSController.deviceInfo])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        self.fail("could not connect: \(String(describing: error))")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        self.fail("disconnected: \(String(describing: error))")
    }
}

extension SVSController: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard let services = peripheral.services, services.contains(where: { $0.uuid == SVSController.service }) else {
            self.fail("no SVS service: \(String(describing: error))")
            return
        }
        services.forEach {
            peripheral.discoverCharacteristics([$0.uuid == SVSController.service ? SVSController.commands : SVSController.serialNumber], for: $0)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral, service.uuid == SVSController.service else { return }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == SVSController.commands }) else {
            self.fail("no SVS characteristic: \(String(describing: error))")
            return
        }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic.uuid == SVSController.commands else { return }
        guard characteristic.isNotifying else {
            self.fail("no notifications: \(String(describing: error))")
            return
        }
        self.startSession(peripheral: peripheral, characteristic: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral else { return }
        self.keepAliveUnanswered = false
        guard characteristic.uuid == SVSController.commands, let data = characteristic.value else { return }
        self.session?.receive(data)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        // Not fatal: the session reads back after every write, and gives up if the sub has gone quiet.
        if let error = error { DLog("SVS write failed: \(error)") }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === self.peripheral, invalidatedServices.contains(where: { $0.uuid == SVSController.service }) else { return }
        self.fail("its services changed")
    }
}
