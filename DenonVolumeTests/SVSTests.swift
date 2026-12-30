//
//  SVSTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

final class SVSTests: XCTestCase {
    private static let timing = SVSSession.Timing(replyTimeout: 0.1, commandGap: 0.03, settleDelay: 0.06, maxReads: 3)

    /// Answers as an SB-3000 does: replies come in 20-byte pieces, and writes aren't echoed.
    private final class FakeSub {
        var volume: Int16 = -200 // tenths of a dB
        var ignoredCommands = 0
        var ignoresWrites = false
        var received = [Data]()
        var writes: [Data] { return self.received.filter { $0[1] == 0xF0 } }
        weak var session: SVSSession?

        func handle(_ data: Data) {
            self.received.append(data)
            guard self.ignoredCommands == 0 else {
                self.ignoredCommands -= 1
                return
            }
            if data[1] == 0xF0 {
                if !self.ignoresWrites { self.volume = Int16(bitPattern: UInt16(data[13]) | UInt16(data[14]) << 8) }
                return
            }
            let reply = data == SVSProtocol.readAllSettings ? self.allSettings : SVSTests.reply(offset: 0x2C, data: self.volumeBytes)
            stride(from: 0, to: reply.count, by: 20).forEach { start in
                let piece = Data(reply[start..<min(start + 20, reply.count)])
                DispatchQueue.main.async { self.session?.receive(piece) }
            }
        }

        var volumeBytes: [UInt8] {
            let bits = UInt16(bitPattern: self.volume)
            return [UInt8(bits & 0xFF), UInt8(bits >> 8)]
        }

        /// All 52 bytes of settings, with a standby frame right behind them.
        var allSettings: Data {
            let settings = [UInt8](repeating: 0, count: 0x2C) + self.volumeBytes + [UInt8](repeating: 0, count: 6)
            return SVSTests.reply(offset: 0, data: settings) + SVSTests.reply(offset: 4, data: [20, 0])
        }
    }

    private static func reply(offset: UInt8, data: [UInt8]) -> Data {
        return SVSProtocol.frame(type: [0xF2, 0], body: [0xC4, 0, 0, 0x20, 4, 0, 0, 0, offset, 0, UInt8(data.count), 0] + data)
    }

    private var sub: FakeSub!
    private var session: SVSSession!
    private var volumes = [Double]()
    private var unresponsiveCount = 0

    override func setUp() {
        super.setUp()
        let sub = FakeSub()
        self.sub = sub
        self.session = SVSSession(timing: SVSTests.timing) { sub.handle($0) }
        sub.session = self.session
        self.volumes = []
        self.unresponsiveCount = 0
        self.session.onVolume = { [weak self] in self?.volumes.append($0) }
        self.session.onUnresponsive = { [weak self] in self?.unresponsiveCount += 1 }
    }

    override func tearDown() {
        self.session = nil
        self.sub = nil
        super.tearDown()
    }

    private func wait(_ what: String, until condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 5), .completed, what)
    }

    private func hex(_ string: String) -> Data {
        return Data(string.split(separator: " ").map { UInt8($0, radix: 16)! })
    }

    // MARK: Frames

    /// The expected bytes come from pySVS's encoder.
    func testCommandsMatchPySVS() {
        XCTAssertEqual(SVSProtocol.readVolume, hex("aa f1 1f 0f 00 04 00 00 00 2c 00 02 00 fc ad"))
        XCTAssertEqual(SVSProtocol.writeVolume(-20), hex("aa f0 1f 11 00 04 00 00 00 2c 00 02 00 38 ff da 8b"))
        XCTAssertEqual(SVSProtocol.writeVolume(-15), hex("aa f0 1f 11 00 04 00 00 00 2c 00 02 00 6a ff 07 e3"))
        XCTAssertEqual(SVSProtocol.writeVolume(0), hex("aa f0 1f 11 00 04 00 00 00 2c 00 02 00 00 00 16 19"))
    }

    func testVolumesAreClamped() {
        XCTAssertEqual(SVSProtocol.writeVolume(5), SVSProtocol.writeVolume(0))
        XCTAssertEqual(SVSProtocol.writeVolume(-90), SVSProtocol.writeVolume(-60))
    }

    func testFramesAreFoundHoweverTheyAreSplit() {
        let stream = Data([0x01, 0xAA]) + self.sub.allSettings
        for cut in 0...stream.count {
            var assembler = SVSProtocol.FrameAssembler()
            let frames = assembler.add(Data(stream.prefix(cut))) + assembler.add(Data(stream.dropFirst(cut)))
            XCTAssertEqual(frames.count, 2, "cut at \(cut)")
            XCTAssertEqual(frames.compactMap(SVSProtocol.volume(in:)), [-20], "cut at \(cut)")
        }
    }

    func testCorruptAndImplausibleVolumesAreRejected() {
        var corrupt = SVSTests.reply(offset: 0x2C, data: [0x38, 0xFF])
        corrupt[17] ^= 1
        var assembler = SVSProtocol.FrameAssembler()
        XCTAssertEqual(assembler.add(corrupt).count, 0)

        let tooLoud = [UInt8](SVSTests.reply(offset: 0x2C, data: [100, 0])) // +10 dB
        XCTAssertNil(SVSProtocol.volume(in: tooLoud))
        let tooShort = [UInt8](SVSProtocol.frame(type: [0xF2, 0], body: [0xC4, 0, 0, 0x20, 4, 0, 0, 0, 0x2C, 0, 2, 0]))
        XCTAssertNil(SVSProtocol.volume(in: tooShort))
    }

    // MARK: Session

    func testReadsTheVolumeOnStart() {
        self.session.start()
        self.wait("volume") { self.volumes == [-20] }
        XCTAssertEqual(self.sub.received, [SVSProtocol.readVolume])
    }

    func testRetriesWithAFullReadWhenThereIsNoAnswer() {
        self.sub.ignoredCommands = 1
        self.session.start()
        self.wait("volume") { self.volumes == [-20] }
        XCTAssertEqual(self.sub.received, [SVSProtocol.readVolume, SVSProtocol.readAllSettings])
        XCTAssertEqual(self.unresponsiveCount, 0)
    }

    func testGivesUpOnASilentSub() {
        self.sub.ignoredCommands = .max
        self.session.start()
        self.wait("unresponsive") { self.unresponsiveCount == 1 }
        XCTAssertEqual(self.sub.received.count, 3)
        XCTAssertEqual(self.volumes, [])
    }

    func testAFastSwipeSendsTheFirstAndLastVolumeThenReadsBackOnce() {
        self.session.start()
        self.wait("volume") { self.volumes == [-20] }
        Thread.sleep(forTimeInterval: SVSTests.timing.commandGap)
        for volume in stride(from: -21.0, through: -30.0, by: -1) {
            self.session.setVolume(volume)
        }
        self.wait("read back") { self.volumes == [-20, -30] }
        XCTAssertEqual(self.sub.writes, [SVSProtocol.writeVolume(-21), SVSProtocol.writeVolume(-30)])
        XCTAssertEqual(self.sub.received.last, SVSProtocol.readVolume)
        XCTAssertEqual(self.sub.received.count, 4)
    }

    func testReportsTheRealVolumeWhenAWriteDoesNotTake() {
        self.sub.ignoresWrites = true
        self.session.start()
        self.wait("volume") { self.volumes == [-20] }
        self.session.setVolume(-10)
        self.wait("read back") { self.volumes == [-20, -20] }
    }

    func testReportsAreIgnoredWhileWriting() {
        self.session.setVolume(-10)
        self.session.receive(SVSTests.reply(offset: 0x2C, data: [0x38, 0xFF]))
        XCTAssertEqual(self.volumes, [])
        self.wait("read back") { self.volumes == [-10] }
    }
}
