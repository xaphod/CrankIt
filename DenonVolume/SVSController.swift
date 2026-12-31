//
//  SVSController.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import CoreBluetooth
import UIKit

extension Notification.Name {
    /// Which SVS subs are in range, the connection to one, or its volume changed. The object is the SVSController.
    static let svsChanged = Notification.Name("svsChanged")
}

/// Finds SVS subwoofers over Bluetooth LE and keeps a connection to one while the app is in the foreground. Any model
/// the SVS app controls should do: they're recognized by the service they share, never by model. The user chooses a
/// sub once; from then on it's connected to whenever it's in range. Main thread only.
class SVSController: NSObject {
    private static let service = CBUUID(string: "1FEE6ACF-A826-4E37-9635-4D8A01642C5D")
    /// Commands are written here, and replies come as its notifications.
    private static let commands = CBUUID(string: "6409D79D-CD28-479C-A639-92F9E1948B43")
    private static let deviceInfo = CBUUID(string: "180A")
    private static let serialNumber = CBUUID(string: "2A25")

    /// How long a sub gets to connect and report its volume.
    private let connectTimeout = 10.0
    /// How long to try the remembered sub without having seen it, before searching for it.
    private let directConnectTimeout = 5.0
    /// How long to keep showing a sub's volume after losing it.
    private let reconnectTimeout = 10.0
    private let searchInterval = 10.0
    private let keepAliveInterval = 30.0

    /// The sub's volume in dB. Only known while connected: a sub counts as connected once it has reported it.
    private(set) var volume: Double?
    var isConnected: Bool { return self.volume != nil }
    /// The last known volume of a sub that was connected a moment ago, or when the app went to the background, while
    /// getting it back. Only for display: it may have changed since. Never set on a cold start, when the sub is
    /// quite likely out of range.
    private(set) var reconnectingVolume: Double?
    var isReconnecting: Bool { return self.reconnectingVolume != nil }

    /// The subs in range. Not kept up to date while connected.
    private(set) var list = SVSSubList()
    /// The sub the user chose last that couldn't be connected to.
    private(set) var failedChoice: SVSSub?
    /// The sub that's being connected to.
    var connectingID: UUID? { return self.isConnected ? nil : self.peripheral?.identifier }
    /// The connected sub's name.
    var connectedName: String? {
        guard self.isConnected, let id = self.peripheral?.identifier else { return nil }
        return self.list.subs.first { $0.id == id }?.name
    }
    /// Whether there's a sub for the user to choose. The remembered one doesn't count while it's being connected to:
    /// that normally takes a second and needs no choice.
    var hasChoice: Bool {
        guard !self.isConnected else { return false }
        return self.list.subs.contains { $0.id != self.connectingID || self.isUserChoice || self.skipped[$0.id] != nil }
    }

    private static let rememberedKey = "svs.rememberedSub"
    private var rememberedID: UUID? {
        get { return UserDefaults.standard.string(forKey: SVSController.rememberedKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: SVSController.rememberedKey) }
    }

    private var central: CBCentralManager?
    private var peripherals = [UUID: CBPeripheral]()
    private var peripheral: CBPeripheral?
    /// The user chose the current device, rather than it being the remembered one.
    private var isUserChoice = false
    private var session: SVSSession?
    /// Devices that didn't work out, and when to give them another chance.
    private var skipped = [UUID: Date]()
    /// Try the remembered sub first in the next search: that saves waiting for it to be found.
    private var shouldConnectDirectly = true
    /// The current device hasn't been seen: it's only assumed to be there.
    private var isConnectingDirectly = false
    /// There's a Bluetooth connection to the current device, though it may not have reported its volume yet.
    private var isLinked = false
    private var reconnectTimer: Timer?
    private var searchTimer: Timer?
    private var connectTimer: Timer?
    private var keepAliveTimer: Timer?
    private var keepAliveUnanswered = false
    private var isInBackground = false

    /// Asks for permission to use Bluetooth if the user hasn't been asked yet, then starts looking for a sub.
    func start() {
        guard self.central == nil else { return }
        self.isInBackground = UIApplication.shared.applicationState == .background // this runs a moment after launch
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

    /// Connects to a sub from the list, and remembers it once that has worked.
    func choose(_ sub: SVSSub) {
        guard !self.isConnected, let peripheral = self.peripherals[sub.id] else { return }
        self.failedChoice = nil
        if self.peripheral !== peripheral {
            self.disconnect()
            self.connect(to: peripheral)
        }
        self.isUserChoice = true
        self.changed()
    }

    /// The user no longer wants to choose a sub.
    func cancelChoice() {
        self.failedChoice = nil
        guard self.isUserChoice, !self.isConnected else { return }
        self.disconnect()
        self.search()
        self.changed()
    }

    /// Disconnects and forgets the sub, so the user can choose another one, or the same one again.
    func forget() {
        self.rememberedID = nil
        self.endReconnecting()
        if self.isLinked, let id = self.peripheral?.identifier {
            self.list.seen(id: id, name: nil) // it's still there, so offer it right away
        }
        self.disconnect()
        self.search()
        self.changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: .svsChanged, object: self)
    }

    /// A sub accepts one connection at a time: leave it to other devices while we're not in use.
    @objc private func didEnterBackground() {
        self.isInBackground = true
        self.central?.stopScan()
        self.list = SVSSubList()
        self.reconnectTimer?.invalidate()
        self.reconnectingVolume = self.volume ?? self.reconnectingVolume
        self.disconnect()
        self.changed()
    }

    @objc private func willEnterForeground() {
        self.isInBackground = false
        self.skipped = [:]
        self.shouldConnectDirectly = true
        if self.isReconnecting {
            self.startReconnectTimer()
        }
        self.search()
    }

    // MARK: Reconnecting

    private func startReconnectTimer() {
        self.reconnectTimer?.invalidate()
        self.reconnectTimer = Timer.scheduledTimer(withTimeInterval: self.reconnectTimeout, repeats: true) { [weak self] _ in
            // Almost there: that ends by itself, one way or the other.
            guard let self = self, !self.isLinked else { return }
            self.endReconnecting()
            self.changed()
        }
    }

    private func endReconnecting() {
        self.reconnectTimer?.invalidate()
        self.reconnectingVolume = nil
    }

    // MARK: Searching

    private func search() {
        self.searchTimer?.invalidate()
        guard let central = self.central, central.state == .poweredOn, self.peripheral == nil, !self.isInBackground else { return }

        self.list.removeExpired()
        self.changed()
        // A sub the SVS app on this phone is connected to doesn't advertise, but can be shared.
        for connected in central.retrieveConnectedPeripherals(withServices: [SVSController.service]) {
            self.found(connected, name: connected.name)
        }
        guard self.peripheral == nil else { return }
        if self.shouldConnectDirectly {
            self.shouldConnectDirectly = false
            if let id = self.rememberedID, let remembered = central.retrievePeripherals(withIdentifiers: [id]).first {
                self.peripherals[id] = remembered
                self.connect(to: remembered, directly: true)
                return
            }
        }
        // Restarting the scan makes it report devices again, so we know they're still there.
        central.stopScan()
        central.scanForPeripherals(withServices: [SVSController.service])
        self.searchTimer = Timer.scheduledTimer(withTimeInterval: self.searchInterval, repeats: false) { [weak self] _ in
            self?.search()
        }
    }

    private func found(_ peripheral: CBPeripheral, name: String?) {
        let before = self.list.subs
        self.peripherals[peripheral.identifier] = peripheral
        self.list.seen(id: peripheral.identifier, name: name)
        if self.peripheral == nil, peripheral.identifier == self.rememberedID, self.shouldTry(peripheral) {
            self.connect(to: peripheral)
            self.changed()
        } else if self.list.subs != before {
            self.changed()
        }
    }

    private func shouldTry(_ peripheral: CBPeripheral) -> Bool {
        guard let until = self.skipped[peripheral.identifier] else { return true }
        return until < Date()
    }

    // MARK: Connecting

    private func connect(to peripheral: CBPeripheral, directly: Bool = false) {
        DLog("SVS connecting\(directly ? " directly" : "") to \(peripheral.name ?? "unnamed sub")")
        self.searchTimer?.invalidate()
        self.central?.stopScan()
        self.peripheral = peripheral
        self.isConnectingDirectly = directly
        peripheral.delegate = self
        self.central?.connect(peripheral)
        self.startConnectTimer(directly ? self.directConnectTimeout : self.connectTimeout)
    }

    private func startConnectTimer(_ timeout: TimeInterval) {
        self.connectTimer?.invalidate()
        self.connectTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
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
            self.endReconnecting()
            self.rememberedID = self.peripheral?.identifier
            self.skipped = [:]
            self.failedChoice = nil
            self.startKeepAlive()
        }
        self.volume = volume
        self.changed()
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

    /// Gives up on the current device. The remembered one is tried again: right away if it was working, or else later.
    private func fail(_ reason: String) {
        guard let peripheral = self.peripheral else { return }
        DLog("SVS failed: \(reason)")
        if self.isConnected {
            self.list.remove(peripheral.identifier) // most likely it was turned off
            self.reconnectingVolume = self.volume
            self.shouldConnectDirectly = true
            self.startReconnectTimer()
        } else if self.isConnectingDirectly {
            // It wasn't there, which is no reason to pass it over once it's found.
        } else if self.isReconnecting {
            self.list.remove(peripheral.identifier) // try again as soon as it's found again
        } else {
            self.skipped[peripheral.identifier] = Date() + self.searchInterval
            if self.isUserChoice {
                self.failedChoice = self.list.subs.first { $0.id == peripheral.identifier }
            }
        }
        self.disconnect()
        self.search()
        self.changed()
    }

    private func disconnect() {
        self.searchTimer?.invalidate()
        self.connectTimer?.invalidate()
        self.keepAliveTimer?.invalidate()
        self.session = nil
        self.isUserChoice = false
        self.isConnectingDirectly = false
        self.isLinked = false
        self.volume = nil
        if let peripheral = self.peripheral {
            self.peripheral = nil
            if self.central?.state == .poweredOn {
                self.central?.cancelPeripheralConnection(peripheral)
            }
        }
    }
}

extension SVSController: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        DLog("SVS Bluetooth state = \(central.state.rawValue)")
        if central.state == .poweredOn {
            self.search()
        } else {
            // Bluetooth is off, or we're not allowed to use it
            self.list = SVSSubList()
            self.endReconnecting()
            self.disconnect()
            self.changed()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        self.found(peripheral, name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        self.isLinked = true
        if self.isConnectingDirectly {
            self.isConnectingDirectly = false
            self.list.seen(id: peripheral.identifier, name: peripheral.name)
            self.startConnectTimer(self.connectTimeout)
        }
        peripheral.discoverServices([SVSController.service, SVSController.deviceInfo])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        self.fail("could not connect: \(String(describing: error))")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard self.isLinked else {
            // About the connection before this one, which we canceled: this one isn't up yet, and if it can't be made
            // that's reported as a failure to connect. Asking again does no harm if it's still being made.
            DLog("SVS: the previous connection is gone")
            central.connect(peripheral)
            return
        }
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
