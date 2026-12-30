//
//  DenonConnectionTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

final class DenonConnectionTests: XCTestCase {
    static let timing = DenonConnection.Timing(connectTimeout: 0.5, commandTimeout: 0.2, probeTimeout: 0.2, reconnectDelay: 0.01, maxReconnectDelay: 0.05)

    private let queue = DispatchQueue(label: "DenonConnectionTests")
    private var transport: FakeTransport!
    private var connection: DenonConnection!
    private var lines: Locked<[String]>!
    private var closeReasons = [String]() // main thread
    private var readyCount = 0 // main thread

    /// Collects the results of one command, on the main thread.
    final class Outcome {
        var results = [DenonConnection.Result]()
        var result: DenonConnection.Result? { return self.results.first }
    }

    override func setUp() {
        super.setUp()
        self.transport = FakeTransport()
        self.lines = Locked([])
        self.closeReasons = []
        self.readyCount = 0
    }

    override func tearDown() {
        self.connection?.cancel()
        self.connection = nil
        self.transport = nil
        super.tearDown()
    }

    private func start(timing: DenonConnection.Timing = DenonConnectionTests.timing, dialect: DenonConnection.Dialect = .telnet, waitForReady: Bool = true) {
        let lines = self.lines!
        let connection = DenonConnection(transport: self.transport, queue: self.queue, timing: timing, dialect: dialect) { line in
            lines.mutate { $0.append(line) }
        }
        connection.onReady = { [weak self] in self?.readyCount += 1 }
        connection.onClosed = { [weak self] reason in self?.closeReasons.append(reason.name) }
        self.connection = connection
        connection.start()
        if waitForReady {
            self.waitUntil("ready") { self.readyCount == 1 }
        }
    }

    @discardableResult
    private func send(_ command: String, matching pattern: String?, expectsResponse: Bool = true, coalesceKey: String? = nil) -> Outcome {
        let outcome = Outcome()
        self.connection.send(command, matching: pattern, expectsResponse: expectsResponse, coalesceKey: coalesceKey) { result in
            outcome.results.append(result)
        }
        return outcome
    }

    private func verifyLiveness() -> Locked<[Bool]> {
        let answers = Locked([Bool]())
        self.connection.verifyLiveness { isAlive in answers.mutate { $0.append(isAlive) } }
        return answers
    }

    // MARK: - Matching responses

    func testCommandCompletesWithItsResponseLine() {
        self.start()
        let outcome = self.send("MV?", matching: #"MV(?!MAX).*"#)

        self.waitUntil("answered") { outcome.result != nil }
        XCTAssertEqual(outcome.result?.response, "MV45")
        XCTAssertEqual(self.transport.sent, ["MV?"])
        self.waitUntil("both lines parsed") { self.lines.wrapped.count == 2 }
        XCTAssertEqual(self.lines.wrapped, ["MV45", "MVMAX 98"])
    }

    func testResponseSplitAcrossReadsIsReassembled() {
        self.transport.isResponsive = false
        self.start()
        let outcome = self.send("MV?", matching: #"MV(?!MAX).*"#)

        self.transport.deliver("MV4")
        self.spin(0.05)
        XCTAssertNil(outcome.result)
        self.transport.deliver("5\rMVMAX 98\r")

        self.waitUntil("answered") { outcome.result != nil }
        XCTAssertEqual(outcome.result?.response, "MV45")
    }

    func testEventsBeforeTheResponseAreParsedButDoNotAnswerIt() {
        self.transport.isResponsive = false
        self.start()
        let outcome = self.send("MV?", matching: #"MV(?!MAX).*"#)

        self.transport.deliver("SIDVD\rMSSTEREO\r")
        self.waitUntil("events parsed") { self.lines.wrapped == ["SIDVD", "MSSTEREO"] }
        XCTAssertNil(outcome.result)

        self.transport.deliver("MV50\r")
        self.waitUntil("answered") { outcome.result != nil }
        XCTAssertEqual(outcome.result?.response, "MV50")
    }

    func testLineThatArrivedBeforeTheCommandIsNotTakenAsItsAnswer() {
        // The old code kept unrecognised lines in a buffer and could answer a later ZM? with a stale ZMOFF.
        self.transport.isResponsive = false
        self.start()
        self.transport.deliver("ZMOFF\r")
        self.waitUntil("event parsed") { self.lines.wrapped == ["ZMOFF"] }

        let outcome = self.send("ZM?", matching: #"(ZMON)|(ZMOFF)|(PWSTANDBY)"#)
        self.spin(0.05)
        XCTAssertNil(outcome.result)

        self.transport.deliver("ZMON\r")
        self.waitUntil("answered") { outcome.result != nil }
        XCTAssertEqual(outcome.result?.response, "ZMON")
    }

    func testPatternsMatchAtTheStartOfTheLine() {
        self.transport.isResponsive = false
        self.start()
        let outcome = self.send("MUON", matching: "MUON.*")

        self.transport.deliver("Z2MUON\r") // zone 2's mute must not answer the main zone's
        self.spin(0.05)
        XCTAssertNil(outcome.result)

        self.transport.deliver("MUON\r")
        self.waitUntil("answered") { outcome.result != nil }
        XCTAssertEqual(outcome.result?.response, "MUON")
    }

    func testLongLineArrivingInPiecesIsKept() {
        // A HEOS answer listing many players is one long JSON line, split across TCP segments.
        self.transport.isResponsive = false
        self.start(dialect: .heos)
        let outcome = self.send("heos://player/get_players", matching: nil)
        let players = (0..<60).map { #"{"name": "Speaker \#($0)", "pid": \#($0), "model": "HEOS 1", "ip": "192.168.1.\#($0)"}"# }
        let line = #"{"heos": {"command": "player/get_players", "result": "success", "message": ""}, "payload": ["# + players.joined(separator: ", ") + "]}"
        XCTAssertGreaterThan(line.utf8.count, 4096)

        let bytes = Array(line.utf8)
        stride(from: 0, to: bytes.count, by: 1400).forEach { start in
            self.transport.deliver(String(decoding: bytes[start..<min(start + 1400, bytes.count)], as: UTF8.self))
        }
        self.transport.deliver("\r\n")

        self.waitUntil("answered") { outcome.result != nil }
        XCTAssertEqual(outcome.result?.response, line)
    }

    func testLineEndingsAndBlankLinesAreTrimmed() {
        self.transport.isResponsive = false
        self.start()
        self.transport.deliver("\nMV45\r\n\rSIDVD\r")
        self.waitUntil("parsed") { self.lines.wrapped.count == 2 }
        XCTAssertEqual(self.lines.wrapped, ["MV45", "SIDVD"])
    }

    // MARK: - Ordering and coalescing

    func testCommandsAreSentOneAtATimeInOrder() {
        self.transport.isResponsive = false
        self.start()
        let first = self.send("MV?", matching: #"MV(?!MAX).*"#)
        let second = self.send("SI?", matching: "SI.+")

        self.spin(0.05)
        XCTAssertEqual(self.transport.sent, ["MV?"])

        self.transport.deliver("MV45\r")
        self.waitUntil("second sent") { self.transport.sent == ["MV?", "SI?"] }
        self.transport.deliver("SIDVD\r")
        self.waitUntil("both answered") { first.result != nil && second.result != nil }
        XCTAssertEqual(first.result?.response, "MV45")
        XCTAssertEqual(second.result?.response, "SIDVD")
    }

    func testNewerVolumeReplacesQueuedOneAndTheReplacedOneStillCompletes() {
        // The old code silently dropped a volume change while another command was in flight, without ever calling
        // its completion: AudioController then waited forever and the hardware buttons stopped working.
        self.transport.isResponsive = false
        self.start()
        let read = self.send("MV?", matching: #"MV(?!MAX).*"#)
        let older = self.send("MV50", matching: #"MV(?!MAX).*"#, coalesceKey: "volume")
        let newer = self.send("MV51", matching: #"MV(?!MAX).*"#, coalesceKey: "volume")

        self.waitUntil("older superseded") { older.result != nil }
        XCTAssertTrue(older.result?.isSuperseded == true)

        self.transport.deliver("MV45\r")
        self.waitUntil("newer sent") { self.transport.sent == ["MV?", "MV51"] }
        self.transport.deliver("MV51\r")
        self.waitUntil("newer answered") { newer.result != nil }
        XCTAssertEqual(read.result?.response, "MV45")
        XCTAssertEqual(newer.result?.response, "MV51")
        XCTAssertEqual(older.results.count, 1)
    }

    func testCoalescingNeverReplacesTheCommandAlreadySent() {
        self.transport.isResponsive = false
        self.start()
        let first = self.send("MV50", matching: #"MV(?!MAX).*"#, coalesceKey: "volume")
        let second = self.send("MV51", matching: #"MV(?!MAX).*"#, coalesceKey: "volume")

        self.transport.deliver("MV50\r")
        self.waitUntil("second sent") { self.transport.sent == ["MV50", "MV51"] }
        self.transport.deliver("MV51\r")
        self.waitUntil("both answered") { first.result != nil && second.result != nil }
        XCTAssertEqual(first.result?.response, "MV50")
        XCTAssertEqual(second.result?.response, "MV51")
    }

    // MARK: - Every command completes

    func testCommandBeforeConnectedFailsImmediately() {
        self.transport.connectsAutomatically = false
        self.start(waitForReady: false)
        let outcome = self.send("MV?", matching: "MV.*")

        self.waitUntil("failed") { outcome.result != nil }
        XCTAssertTrue(outcome.result?.isNoStream == true)
        XCTAssertEqual(self.transport.sent, [])
    }

    func testOutstandingCommandsFailWhenTheConnectionBreaks() {
        self.transport.isResponsive = false
        self.start()
        let inFlight = self.send("MV?", matching: "MV.*")
        let queued = self.send("SI?", matching: "SI.+")

        self.transport.fail()

        self.waitUntil("both failed") { inFlight.result != nil && queued.result != nil }
        XCTAssertTrue(inFlight.result?.isNoStream == true)
        XCTAssertTrue(queued.result?.isNoStream == true)
        XCTAssertEqual(self.closeReasons, ["transportFailed"])
        XCTAssertEqual(self.transport.cancelCount, 1)
    }

    func testSendErrorClosesTheConnection() {
        self.start()
        self.transport.sendError = POSIXError(.EPIPE)
        let outcome = self.send("MV?", matching: "MV.*")

        self.waitUntil("failed") { outcome.result != nil }
        XCTAssertTrue(outcome.result?.isNoStream == true)
        XCTAssertEqual(self.closeReasons, ["transportFailed"])
    }

    func testCancelFailsOutstandingCommandsWithoutReportingAClose() {
        self.transport.isResponsive = false
        self.start()
        let outcome = self.send("MV?", matching: "MV.*")

        self.connection.cancel()

        self.waitUntil("failed") { outcome.result != nil }
        XCTAssertTrue(outcome.result?.isNoStream == true)
        self.spin(0.05)
        XCTAssertEqual(self.closeReasons, [])
        XCTAssertEqual(self.transport.cancelCount, 1)
        XCTAssertFalse(self.transport.hasEventHandler, "a cancelled connection must not hear from its transport again")
    }

    // MARK: - Noticing a dead connection

    func testReceiverHangingUpClosesTheConnection() {
        // NWConnection stays "ready" after the receiver hangs up; the old code kept using it.
        self.start()
        self.transport.closeByPeer()

        self.waitUntil("closed") { !self.closeReasons.isEmpty }
        XCTAssertEqual(self.closeReasons, ["closedByReceiver"])
        let outcome = self.send("MV?", matching: "MV.*")
        self.waitUntil("failed") { outcome.result != nil }
        XCTAssertTrue(outcome.result?.isNoStream == true)
    }

    func testFailureWhileConnectingIsReported() {
        // Covers NWConnection's .waiting too: the transport reports it as a failure, it doesn't sit there forever.
        self.transport.connectsAutomatically = false
        self.start(waitForReady: false)
        self.waitUntil("transport started") { self.transport.isStarted } // until then the fake has no queue to report on
        self.transport.fail(POSIXError(.ECONNREFUSED))

        self.waitUntil("closed") { !self.closeReasons.isEmpty }
        XCTAssertEqual(self.closeReasons, ["connectFailed"])
    }

    func testConnectingTimesOut() {
        self.transport.connectsAutomatically = false
        self.start(waitForReady: false)

        self.waitUntil("closed", timeout: 2) { !self.closeReasons.isEmpty }
        XCTAssertEqual(self.closeReasons, ["connectTimedOut"])
        XCTAssertEqual(self.readyCount, 0)
    }

    func testSilenceAfterACommandIsProbedAndAnUnansweredProbeClosesTheConnection() {
        self.transport.isResponsive = false // sends go out, nothing comes back: a half-open connection
        self.start()
        let outcome = self.send("MV?", matching: "MV.*")

        self.waitUntil("timed out") { outcome.result != nil }
        XCTAssertTrue(outcome.result?.isTimedOut == true)
        self.waitUntil("probed") { self.transport.sent == ["MV?", DenonConnection.probeCommand] }
        self.waitUntil("closed") { !self.closeReasons.isEmpty }
        XCTAssertEqual(self.closeReasons, ["unresponsive"])
    }

    func testCommandTheReceiverIgnoresDoesNotCloseALiveConnection() {
        self.transport.receiver.update { $0.ignoredCommands = ["Z2?"] } // a receiver without zone 2
        self.start()
        let ignored = self.send("Z2?", matching: nil)

        self.waitUntil("timed out") { ignored.result != nil }
        XCTAssertTrue(ignored.result?.isTimedOut == true)
        self.waitUntil("probed") { self.transport.sent == ["Z2?", DenonConnection.probeCommand] }

        let next = self.send("MV?", matching: #"MV(?!MAX).*"#)
        self.waitUntil("answered") { next.result != nil }
        XCTAssertEqual(next.result?.response, "MV45")
        XCTAssertEqual(self.closeReasons, [])
    }

    func testTimeoutAfterOtherTrafficDoesNotProbe() {
        self.transport.isResponsive = false
        self.start()
        let outcome = self.send("MV?", matching: "MV.*")
        self.transport.deliver("SIDVD\r") // the receiver is talking, just not answering this

        self.waitUntil("timed out") { outcome.result != nil }
        self.spin(0.3)
        XCTAssertEqual(self.transport.sent, ["MV?"])
        XCTAssertEqual(self.closeReasons, [])
    }

    func testVerifyLivenessOnAHealthyConnection() {
        self.start()
        let answers = self.verifyLiveness()

        self.waitUntil("answered") { !answers.wrapped.isEmpty }
        XCTAssertEqual(answers.wrapped, [true])
        XCTAssertEqual(self.transport.sent, [DenonConnection.probeCommand])
        XCTAssertEqual(self.closeReasons, [])
    }

    func testVerifyLivenessClosesADeadConnection() {
        self.transport.isResponsive = false
        self.start()
        let answers = self.verifyLiveness()

        self.waitUntil("answered") { !answers.wrapped.isEmpty }
        XCTAssertEqual(answers.wrapped, [false])
        XCTAssertEqual(self.closeReasons, ["unresponsive"])
    }

    func testProbeGoesAheadOfQueuedCommands() {
        self.transport.isResponsive = false
        self.start()
        self.send("MV?", matching: "MV.*")
        self.send("SI?", matching: "SI.+")
        let answers = self.verifyLiveness()

        self.transport.deliver("MV45\r")
        self.waitUntil("probe sent") { self.transport.sent == ["MV?", DenonConnection.probeCommand] }
        self.transport.deliver("ZMON\r")
        self.waitUntil("queued command sent") { self.transport.sent == ["MV?", DenonConnection.probeCommand, "SI?"] }
        self.waitUntil("answered") { !answers.wrapped.isEmpty }
        XCTAssertEqual(answers.wrapped, [true])
    }

    func testVerifyLivenessWhileNotConnectedIsFalse() {
        self.transport.connectsAutomatically = false
        self.start(waitForReady: false)
        let answers = self.verifyLiveness()

        self.waitUntil("answered") { !answers.wrapped.isEmpty }
        XCTAssertEqual(answers.wrapped, [false])
        XCTAssertEqual(self.transport.sent, [])
    }

    // MARK: - Fire and forget

    func testCommandThatExpectsNoResponseCompletesOnceSent() {
        self.transport.isResponsive = false
        self.start()
        let first = self.send("heos://player/get_now_playing_media?pid=1", matching: nil, expectsResponse: false)
        let second = self.send("heos://system/register_for_change_events?enable=on", matching: nil, expectsResponse: false)

        self.waitUntil("both completed") { first.result != nil && second.result != nil }
        XCTAssertEqual(first.result?.response, "")
        XCTAssertEqual(self.transport.sent.count, 2)
        self.spin(0.3) // past the command timeout: no timeout, no probe
        XCTAssertEqual(self.transport.sent.count, 2)
        XCTAssertEqual(self.closeReasons, [])
    }

    func testCommandThatExpectsNoResponseStillWaitsItsTurn() {
        self.transport.isResponsive = false
        self.start()
        self.send("MV?", matching: "MV.*")
        let fireAndForget = self.send("SI?", matching: nil, expectsResponse: false)

        self.spin(0.05)
        XCTAssertEqual(self.transport.sent, ["MV?"])
        XCTAssertNil(fireAndForget.result)

        self.transport.deliver("MV45\r")
        self.waitUntil("sent") { fireAndForget.result != nil }
        XCTAssertEqual(self.transport.sent, ["MV?", "SI?"])
    }

    // MARK: - HEOS dialect

    func testHEOSCommandsEndInNewline() {
        self.start(dialect: .heos)
        self.send("heos://player/get_players", matching: nil)

        self.waitUntil("sent") { !self.transport.rawSent.isEmpty }
        XCTAssertEqual(self.transport.rawSent.first, Data("heos://player/get_players\n".utf8))
    }

    func testHEOSAnswersEndingInCRLFAreSplitIntoLines() {
        self.transport.isResponsive = false
        self.start(dialect: .heos)
        let outcome = self.send("heos://player/get_players", matching: nil)

        self.transport.deliver("{\"heos\": {\"command\": \"player/get_players\"}}\r\n{\"heos\": {\"command\": \"event/players_changed\"}}\r\n")

        self.waitUntil("both lines parsed") { self.lines.wrapped.count == 2 }
        XCTAssertEqual(self.lines.wrapped, ["{\"heos\": {\"command\": \"player/get_players\"}}", "{\"heos\": {\"command\": \"event/players_changed\"}}"])
        XCTAssertEqual(outcome.result?.response, "{\"heos\": {\"command\": \"player/get_players\"}}")
    }

    func testHEOSProbeIsAHeartBeat() {
        self.transport.responseTerminator = "\r\n"
        self.start(dialect: .heos)
        let alive = self.verifyLiveness()

        self.waitUntil("answered") { !alive.wrapped.isEmpty }
        XCTAssertEqual(alive.wrapped, [true])
        XCTAssertEqual(self.transport.sent, ["heos://system/heart_beat"])
    }

    func testUnansweredHEOSHeartBeatClosesTheConnection() {
        self.transport.isResponsive = false
        self.start(dialect: .heos)
        let alive = self.verifyLiveness()

        self.waitUntil("answered") { !alive.wrapped.isEmpty }
        XCTAssertEqual(alive.wrapped, [false])
        XCTAssertEqual(self.closeReasons, ["unresponsive"])
    }

    // MARK: - Timing

    func testReconnectDelayBacksOffUpToTheMaximum() {
        let timing = DenonConnection.Timing()
        XCTAssertEqual((0..<7).map { timing.reconnectDelay(attempt: $0) }, [0.3, 0.6, 1.2, 2.4, 4, 4, 4])
    }
}
