//
//  NetworkTransportTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

/// The real Network.framework transport, against a pretend receiver on the loopback interface.
final class NetworkTransportTests: XCTestCase {
    static let timing = DenonConnection.Timing(connectTimeout: 2, commandTimeout: 0.3, probeTimeout: 0.3, reconnectDelay: 0.05, maxReconnectDelay: 0.2)

    private var server: FakeDenonServer!
    private var dc: DenonController!

    override func setUpWithError() throws {
        try super.setUpWithError()
        self.server = try FakeDenonServer()
    }

    override func tearDown() {
        self.dc?.canReconnect = false
        self.dc?.disconnect()
        self.dc = nil
        self.server?.stop()
        self.server = nil
        super.tearDown()
    }

    private func connectAndLoad() {
        let device = Receiver.Device(friendlyName: "Test", manufacturer: "Denon", modelDescription: nil, modelName: nil, modelNumber: nil)
        self.dc = DenonController(receiver: Receiver(ipAddress: "127.0.0.1", device: device), port: self.server.port, timing: NetworkTransportTests.timing)
        self.dc.connect()
        self.waitForInitialState(acceptedCount: 1)
    }

    private func waitForInitialState(acceptedCount: Int, file: StaticString = #filePath, line: UInt = #line) {
        self.waitUntil("connection \(acceptedCount) loaded its state", timeout: 5, file: file, line: line) {
            self.server.acceptedCount == acceptedCount && self.dc.isConnected && self.server.receiver.snapshot.received.filter { $0 == "PSMULTEQ: ?" }.count == acceptedCount
        }
    }

    private func setVolumeAndWait(_ volume: Double, file: StaticString = #filePath, line: UInt = #line) -> Double? {
        let result = Locked([Double?]())
        self.dc.setVolume(volume, isZone2: false) { value, _ in
            result.mutate { $0.append(value) }
        }
        self.waitUntil("volume set", file: file, line: line) { !result.wrapped.isEmpty }
        return result.wrapped.first ?? nil
    }

    func testConnectsAndSetsTheVolume() {
        self.connectAndLoad()

        XCTAssertEqual(self.setVolumeAndWait(50), 50)
        XCTAssertEqual(self.server.receiver.snapshot.mainVolume, 50)
    }

    func testReconnectsAfterTheReceiverHangsUp() {
        self.connectAndLoad()

        self.server.disconnectClients()

        self.waitForInitialState(acceptedCount: 2)
        XCTAssertEqual(self.setVolumeAndWait(55), 55)
    }

    func testUnresponsiveReceiverIsReplacedWhenTheAppBecomesActive() {
        self.connectAndLoad()
        self.server.isResponsive = false // the socket stays open, nothing comes back

        self.dc.applicationDidBecomeActive()

        self.waitUntil("dead connection noticed", timeout: 5) { !self.dc.isConnected }
        self.server.isResponsive = true
        self.waitUntil("reconnected", timeout: 5) { self.server.acceptedCount >= 2 && self.dc.isConnected }
        self.waitUntil("state loaded", timeout: 5) { self.dc.lastVolume != nil }
        XCTAssertEqual(self.setVolumeAndWait(60), 60)
    }

    func testRefusedConnectionIsReportedInsteadOfWaitingForever() throws {
        // NWConnection reports a refused connection as .waiting, and on its own only retries on a network change.
        let closedPort = self.server.port
        self.server.stop()
        let transport = NWConnectionTransport(host: "127.0.0.1", port: closedPort, connectTimeout: 2)
        let queue = DispatchQueue(label: "NetworkTransportTests")
        let failed = expectation(description: "failed")
        failed.assertForOverFulfill = false
        transport.eventHandler = { event in
            if case .failed = event { failed.fulfill() }
        }
        transport.start(queue: queue)

        wait(for: [failed], timeout: 3)
        queue.sync { transport.cancel() }
    }
}
