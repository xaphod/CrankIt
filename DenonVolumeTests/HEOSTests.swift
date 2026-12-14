//
//  HEOSTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

/// The HEOS connection (now playing, transport controls) next to the telnet one.
final class HEOSTests: XCTestCase {
    static let timing = DenonConnection.Timing(connectTimeout: 0.5, commandTimeout: 0.2, probeTimeout: 0.2, reconnectDelay: 0.02, maxReconnectDelay: 0.1)
    static let registered = "heos://system/register_for_change_events?enable=on"

    private var receiver: FakeReceiver!
    private var telnetTransports = [FakeTransport]() // created on the main thread, by the controller
    private var heosTransports = [FakeTransport]()
    /// Called for each new HEOS transport, before the connection starts it.
    private var configureHEOS: ((FakeTransport) -> Void)?
    private var dc: DenonController!

    override func setUp() {
        super.setUp()
        self.receiver = FakeReceiver()
        self.telnetTransports = []
        self.heosTransports = []
        self.configureHEOS = nil
        let device = Receiver.Device(friendlyName: "Test", manufacturer: "Denon", modelDescription: nil, modelName: nil, modelNumber: nil)
        self.dc = DenonController(receiver: Receiver(ipAddress: "192.0.2.1", device: device), timing: HEOSTests.timing) { [unowned self] _, port, _ in
            let transport = FakeTransport(receiver: self.receiver)
            if port == 1255 {
                transport.responseTerminator = "\r\n"
                self.configureHEOS?(transport)
                self.heosTransports.append(transport)
            } else {
                self.telnetTransports.append(transport)
            }
            return transport
        }
    }

    override func tearDown() {
        self.dc?.canReconnect = false
        self.dc?.disconnect()
        self.dc = nil
        super.tearDown()
    }

    private func waitForHEOSRegistered(transportCount: Int, file: StaticString = #filePath, line: UInt = #line) {
        self.waitUntil("HEOS connection \(transportCount) registered for change events", file: file, line: line) {
            self.heosTransports.count == transportCount && self.heosTransports.last?.sent.contains(HEOSTests.registered) == true && self.dc.heosConnection != nil
        }
    }

    // MARK: -

    func testHEOSConnectsAndRegistersForChangeEvents() {
        self.dc.connect()

        self.waitForHEOSRegistered(transportCount: 1)
        self.waitUntil("play state read") { self.heosTransports[0].sent.last == "heos://player/get_play_state?pid=-1320513458" }
        XCTAssertEqual(Array(self.heosTransports[0].sent.prefix(2)), ["heos://player/get_players", "heos://player/get_now_playing_media?pid=-1320513458"])
        XCTAssertEqual(self.dc.heosHandler.pid, -1320513458)
        self.waitUntil("play state applied") { self.dc.heosHandler.playState == .play }
    }

    func testDeadHEOSConnectionIsReplacedWhenTheAppBecomesActive() {
        // Same as the telnet connection: after hours away it can be dead without anyone noticing.
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)
        self.heosTransports[0].isResponsive = false

        self.dc.applicationDidBecomeActive()

        // The new connection registers for change events again: the old one's registration died with it.
        self.waitForHEOSRegistered(transportCount: 2)
        XCTAssertEqual(self.heosTransports[0].sent.last, "heos://system/heart_beat")
        XCTAssertEqual(self.heosTransports[0].cancelCount, 1)
        XCTAssertEqual(self.telnetTransports.count, 1, "the telnet connection was fine and is kept")
    }

    func testLiveHEOSConnectionRefreshesNowPlayingWhenTheAppBecomesActive() {
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)
        self.waitUntil("play state read") { self.heosTransports[0].sent.last == "heos://player/get_play_state?pid=-1320513458" }

        self.dc.applicationDidBecomeActive()

        self.waitUntil("now playing asked again") {
            Array(self.heosTransports[0].sent.suffix(2)) == ["heos://system/heart_beat", "heos://player/get_now_playing_media?pid=-1320513458"]
        }
        XCTAssertEqual(self.heosTransports.count, 1)
    }

    func testHEOSConnectionDroppedByTheReceiverIsReopened() {
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)

        self.heosTransports[0].closeByPeer()

        self.waitForHEOSRegistered(transportCount: 2)
    }

    func testReceiverWithoutHEOSIsNotRetriedInALoop() {
        self.configureHEOS = { $0.failureOnStart = POSIXError(.ECONNREFUSED) }
        self.dc.connect()
        self.waitUntil("telnet connected") { self.dc.isConnected }

        self.spin(0.3) // several reconnect delays
        XCTAssertEqual(self.heosTransports.count, 1)
        XCTAssertNil(self.dc.heosConnection)

        self.dc.applicationDidBecomeActive() // one more try each time the app comes back
        self.waitUntil("tried again") { self.heosTransports.count == 2 }
        self.spin(0.3)
        XCTAssertEqual(self.heosTransports.count, 2)
    }
}
