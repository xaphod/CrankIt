//
//  DenonControllerTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

final class DenonControllerTests: XCTestCase {
    static let timing = DenonConnection.Timing(connectTimeout: 0.5, commandTimeout: 0.2, probeTimeout: 0.2, reconnectDelay: 0.02, maxReconnectDelay: 0.1)

    private var receiver: FakeReceiver!
    private var transports = [FakeTransport]() // telnet ones, created on the main thread by connect()
    /// Called for each new transport with its index, before the connection starts it.
    private var configureTransport: ((FakeTransport, Int) -> Void)?
    private var dc: DenonController!

    override func setUp() {
        super.setUp()
        self.receiver = FakeReceiver()
        self.transports = []
        self.configureTransport = nil
    }

    override func tearDown() {
        self.dc?.canReconnect = false
        self.dc?.disconnect()
        self.dc = nil
        super.tearDown()
    }

    private func makeController(timing: DenonConnection.Timing = DenonControllerTests.timing) {
        let device = Receiver.Device(friendlyName: "Test", manufacturer: "Denon", modelDescription: nil, modelName: nil, modelNumber: nil)
        self.dc = DenonController(receiver: Receiver(ipAddress: "192.0.2.1", device: device), timing: timing) { [unowned self] _, port, _ in
            guard port == 23 else {
                // HEOS: these tests are about the telnet connection, so play a receiver without HEOS.
                let heos = FakeTransport()
                heos.failureOnStart = POSIXError(.ECONNREFUSED)
                return heos
            }
            let transport = FakeTransport(receiver: self.receiver)
            self.configureTransport?(transport, self.transports.count)
            self.transports.append(transport)
            return transport
        }
    }

    /// Connects and waits until the whole initial state has been read.
    private func connectAndLoad(timing: DenonConnection.Timing = DenonControllerTests.timing) {
        self.makeController(timing: timing)
        self.dc.connect()
        self.waitForInitialState(transportCount: 1)
    }

    private func waitForInitialState(transportCount: Int, file: StaticString = #filePath, line: UInt = #line) {
        self.waitUntil("connection \(transportCount) loaded its state", file: file, line: line) {
            self.transports.count == transportCount && self.dc.isConnected && self.transports.last?.sent.contains("PSMULTEQ: ?") == true
        }
    }

    private func setVolume(_ volume: Double) -> Locked<[(Double?, CommandError?)]> {
        let results = Locked([(Double?, CommandError?)]())
        self.dc.setVolume(volume, isZone2: false) { value, error in
            results.mutate { $0.append((value, error)) }
        }
        return results
    }

    // MARK: -

    func testConnectReadsTheReceiversState() {
        self.connectAndLoad()

        self.waitUntil("state applied") { self.dc.lastSource != nil && self.dc.zone2Mute != nil }
        XCTAssertEqual(self.dc.lastPower, true)
        XCTAssertEqual(self.dc.lastVolume, 45)
        XCTAssertEqual(self.dc.lastMute, false)
        XCTAssertEqual(self.dc.lastSource?.input, .dvd)
        XCTAssertEqual(self.dc.zone2Power, true)
        XCTAssertEqual(self.dc.zone2Volume, 40)
        XCTAssertEqual(self.dc.zone2Mute, false)
    }

    func testReconnectsAfterTheReceiverHangsUp() {
        self.connectAndLoad()

        self.transports[0].closeByPeer()

        self.waitForInitialState(transportCount: 2)
        XCTAssertEqual(self.transports[0].cancelCount, 1)
        let results = self.setVolume(50)
        self.waitUntil("volume set") { !results.wrapped.isEmpty }
        XCTAssertEqual(results.wrapped.first?.0, 50)
    }

    func testReplacingTheConnectionLeavesExactlyOneConnectionOpen() {
        // The old code let the replaced connection's "cancelled" event wipe out the new connection. The new one
        // stayed open but forgotten, holding the receiver's single telnet slot, and the next attempt was refused
        // until the app was killed.
        self.connectAndLoad()

        self.dc.connect() // e.g. "Force reconnect now"

        self.waitForInitialState(transportCount: 2)
        self.spin(0.3) // well past the reconnect delay: nothing else may happen
        XCTAssertEqual(self.transports.count, 2)
        XCTAssertEqual(self.transports[0].cancelCount, 1)
        XCTAssertEqual(self.transports[1].cancelCount, 0)
        XCTAssertTrue(self.dc.isConnected)

        let sentBefore = self.transports[0].sent.count
        let results = self.setVolume(50)
        self.waitUntil("volume set") { !results.wrapped.isEmpty }
        XCTAssertEqual(results.wrapped.first?.0, 50)
        XCTAssertEqual(self.transports[0].sent.count, sentBefore, "nothing may go to the replaced connection")
        XCTAssertEqual(self.transports[1].sent.last, "MV50")
    }

    func testDeadConnectionIsReplacedWhenTheAppBecomesActive() {
        // The reported bug: back in the app after hours, the connection looks fine but the receiver is gone.
        self.connectAndLoad()
        self.transports[0].isResponsive = false

        self.dc.applicationDidBecomeActive()

        self.waitForInitialState(transportCount: 2)
        XCTAssertEqual(self.transports[0].sent.last, DenonConnection.probeCommand)
        XCTAssertEqual(self.transports[0].cancelCount, 1)
        let results = self.setVolume(50)
        self.waitUntil("volume set") { !results.wrapped.isEmpty }
        XCTAssertEqual(results.wrapped.first?.0, 50)
    }

    func testHealthyConnectionIsKeptWhenTheAppBecomesActive() {
        // Coming back must stay instant: no reconnect, just a probe and a volume refresh.
        self.connectAndLoad()
        self.receiver.update { $0.mainVolume = 52 } // changed with the remote while we were away

        self.dc.applicationDidBecomeActive()

        self.waitUntil("volume refreshed") { self.dc.lastVolume == 52 }
        self.spin(0.1)
        XCTAssertEqual(self.transports.count, 1)
        XCTAssertEqual(Array(self.transports[0].sent.suffix(2)), [DenonConnection.probeCommand, "MV?"])
        XCTAssertTrue(self.dc.isConnected)
    }

    func testBecomingActiveWhileDisconnectedReconnectsWithoutWaitingForTheBackoff() {
        var timing = DenonControllerTests.timing
        timing.reconnectDelay = 30
        timing.maxReconnectDelay = 30
        self.connectAndLoad(timing: timing)
        self.transports[0].closeByPeer()
        self.waitUntil("disconnected") { !self.dc.isConnected }
        self.spin(0.1)
        XCTAssertEqual(self.transports.count, 1, "the next attempt is 30s away")

        self.dc.applicationDidBecomeActive()

        self.waitForInitialState(transportCount: 2)
    }

    func testEveryVolumeChangeCompletesAndTheLastOneWins() {
        self.connectAndLoad()
        let values = (0..<20).map { 46.0 + Double($0) }
        var results = [Locked<[(Double?, CommandError?)]>]()

        values.forEach { results.append(self.setVolume($0)) } // a fast swipe

        self.waitUntil("all completed") { results.allSatisfy { !$0.wrapped.isEmpty } }
        XCTAssertTrue(results.allSatisfy { $0.wrapped.count == 1 }, "each completion is called exactly once")
        self.waitUntil("receiver at the last value") { self.receiver.snapshot.mainVolume == values.last }
        XCTAssertEqual(results.last?.wrapped.first?.0, values.last)
        XCTAssertEqual(self.dc.lastVolume, values.last)
    }

    func testVolumeChangeOnADeadConnectionCompletesAndTheConnectionRecovers() {
        self.connectAndLoad()
        self.transports[0].isResponsive = false

        let first = self.setVolume(50)
        self.waitUntil("first completed") { !first.wrapped.isEmpty }
        XCTAssertNil(first.wrapped.first?.0)
        if case .some(.tryAgain) = first.wrapped.first?.1 {} else {
            XCTFail("expected .tryAgain, got \(String(describing: first.wrapped.first?.1))")
        }

        self.waitForInitialState(transportCount: 2)
        let second = self.setVolume(52)
        self.waitUntil("second completed") { !second.wrapped.isEmpty }
        XCTAssertEqual(second.wrapped.first?.0, 52)
    }

    func testRefusedConnectionsAreRetriedUntilTheReceiverAccepts() {
        // The old code left a refused connection in .waiting forever.
        self.configureTransport = { transport, index in
            if index < 3 {
                transport.failureOnStart = POSIXError(.ECONNREFUSED)
            }
        }
        self.makeController()

        self.dc.connect()

        self.waitForInitialState(transportCount: 4)
    }

    func testCommandWhileDisconnectedFailsFastAndBringsTheConnectionBack() {
        self.connectAndLoad()
        self.dc.disconnect()

        let results = self.setVolume(50)

        XCTAssertEqual(results.wrapped.count, 1, "fails right away instead of waiting")
        if case .some(.noStream) = results.wrapped.first?.1 {} else {
            XCTFail("expected .noStream, got \(String(describing: results.wrapped.first?.1))")
        }
        self.waitForInitialState(transportCount: 2)
    }

    func testNoReconnectOnceTheUIHasGoneAway() {
        self.connectAndLoad()
        self.dc.canReconnect = false

        self.transports[0].closeByPeer()

        self.waitUntil("disconnected") { !self.dc.isConnected }
        self.spin(0.3)
        XCTAssertEqual(self.transports.count, 1)
    }

    func testPowerButtonWorksOnAReceiverWithoutZone2() {
        // Z2? goes unanswered, so zone 2's power stays unknown: that used to make every power toggle fail.
        self.receiver.update { $0.ignoredCommands = ["Z2?", "Z2MU?"] }
        self.connectAndLoad()
        XCTAssertNil(self.dc.zone2Power)
        let turnedOff = Locked([DenonController.InitialState?]())

        self.dc.togglePowerState(isZone2: false) { state in turnedOff.mutate { $0.append(state) } }

        self.waitUntil("toggled", timeout: 3) { !turnedOff.wrapped.isEmpty }
        XCTAssertEqual(turnedOff.wrapped.first??.poweredOn, false)
        XCTAssertEqual(self.receiver.snapshot.mainPower, false)
        XCTAssertEqual(self.dc.lastPower, false)
    }

    func testSystemPowerOnDoesNotMeanTheMainZoneIsOn() {
        self.connectAndLoad()
        self.receiver.update {
            $0.mainPower = false
            $0.zone2Power = false
        }
        self.transports[0].deliver("PWSTANDBY\r") // everything off with the remote
        self.waitUntil("off") { self.dc.lastPower == false && self.dc.zone2Power == false }

        // Then only zone 2 on: the receiver says PWON, and Z2ON.
        self.receiver.update { $0.zone2Power = true }
        self.transports[0].deliver("PWON\rZ2ON\r")

        self.waitUntil("asked which zones are on", timeout: 3) { self.transports[0].sent.suffix(2).contains("Z2?") }
        self.spin(0.1)
        XCTAssertEqual(self.dc.zone2Power, true)
        XCTAssertEqual(self.dc.lastPower, false, "PWON used to mark the main zone on")
    }

    func testVolumeSettingsAcceptADecimalCommaAndStayInRange() {
        XCTAssertEqual(DenonController.volumeSetting(from: "45"), 45)
        XCTAssertEqual(DenonController.volumeSetting(from: "45,5"), 45.5, "the decimal keypad's separator in many locales")
        XCTAssertEqual(DenonController.volumeSetting(from: " 45.5 "), 45.5)
        XCTAssertEqual(DenonController.volumeSetting(from: "45.3"), 45.5, "rounded to the receiver's 0.5 steps")
        XCTAssertEqual(DenonController.volumeSetting(from: "0"), 0)
        XCTAssertEqual(DenonController.volumeSetting(from: "98"), 98)
        XCTAssertNil(DenonController.volumeSetting(from: "98.5"))
        XCTAssertNil(DenonController.volumeSetting(from: "-1"))
        XCTAssertNil(DenonController.volumeSetting(from: "loud"))
        XCTAssertNil(DenonController.volumeSetting(from: ""))
        XCTAssertNil(DenonController.volumeSetting(from: nil))
    }

    func testHardwareButtonVolumeIsPerZoneAndStaysInTheSliderRange() {
        self.connectAndLoad() // main zone 45, zone 2 40
        self.dc.minimumVolume = 30
        self.dc.maxAllowedSafeVolume = 80
        defer {
            UserDefaults.standard.removeObject(forKey: "dc.minimumVolume")
            UserDefaults.standard.removeObject(forKey: "dc.maximumVolume")
        }

        XCTAssertEqual(self.dc.volumeBetween0and1(isZone2: false)!, 0.3, accuracy: 0.0001)
        XCTAssertEqual(self.dc.volumeBetween0and1(isZone2: true)!, 0.2, accuracy: 0.0001, "zone 2's own volume, not the main zone's")

        // Above the limit (a preset can go there) or below the minimum: the phone's slider only goes from 0 to 1.
        self.dc.lastVolume = 90
        XCTAssertEqual(self.dc.volumeBetween0and1(isZone2: false), 1)
        self.dc.lastVolume = 20
        XCTAssertEqual(self.dc.volumeBetween0and1(isZone2: false), 0)
    }

    func testSwipingWhileMutedDoesNotQueueAMuteReadPerStep() {
        self.connectAndLoad()
        self.receiver.update { $0.mainMute = true }
        self.transports[0].deliver("MUON\r")
        self.waitUntil("muted") { self.dc.lastMute == true }
        let readsBefore = self.transports[0].sent.filter { $0 == "MU?" }.count
        var rejected = 0

        (0..<40).forEach { step in // a swipe
            self.dc.setVolume(46 + Double(step) * 0.5, isZone2: false) { _, error in
                if case .some(.cannotChangeVolumeWhileMuted) = error { rejected += 1 }
            }
        }

        self.waitUntil("all rejected") { rejected == 40 }
        self.spin(0.2)
        XCTAssertLessThanOrEqual(self.transports[0].sent.filter { $0 == "MU?" }.count - readsBefore, 1, "used to be one MU? and one Z2MU? per step")
        XCTAssertEqual(self.receiver.snapshot.mainVolume, 45)
    }

    func testReceiverWithoutZone2IsNotAskedForZone2Mute() {
        // Every Z2MU? would wait out the command timeout, after each mute toggle too.
        self.receiver.update { $0.ignoredCommands = ["Z2?", "Z2MU?"] }
        self.connectAndLoad()
        var done = false

        self.dc.readMuteState { _ in done = true }

        self.waitUntil("read") { done }
        XCTAssertFalse(self.transports[0].sent.contains("Z2MU?"))
    }

    func testMainZonePowerEventsUpdateTheState() {
        self.connectAndLoad()

        self.transports[0].deliver("ZMOFF\r") // switched off with the remote

        self.waitUntil("power off") { self.dc.lastPower == false }
        self.transports[0].deliver("ZMON\r")
        self.waitUntil("power on") { self.dc.lastPower == true }
    }
}
