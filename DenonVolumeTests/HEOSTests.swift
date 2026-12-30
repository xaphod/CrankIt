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
        self.dc.heosHandler.retryDelay = 0.05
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

    /// Delivers a line from the receiver's HEOS side.
    private func heos(_ json: String) {
        self.heosTransports[0].deliver(json + "\r\n")
    }

    // MARK: -

    func testHEOSReadsTheStateThenRegistersForChangeEvents() {
        self.dc.connect()

        self.waitForHEOSRegistered(transportCount: 1)
        // The order the spec recommends (2.1.1)
        XCTAssertEqual(self.heosTransports[0].sent, [
            "heos://player/get_players",
            "heos://player/get_now_playing_media?pid=-1320513458",
            "heos://player/get_play_state?pid=-1320513458",
            HEOSTests.registered,
        ])
        XCTAssertEqual(self.dc.heosHandler.pid, -1320513458)
        self.waitUntil("play state applied") { self.dc.heosHandler.playState == .play }
    }

    func testRegistersForChangeEventsEvenWhenNowPlayingCantBeRead() {
        // Used to register only after a now playing answer decoded: no live updates at all otherwise.
        self.receiver.update { $0.ignoredCommands = ["heos://player/get_now_playing_media?pid=-1320513458"] }
        self.dc.connect()

        self.waitForHEOSRegistered(transportCount: 1)
        self.waitUntil("play state applied") { self.dc.heosHandler.playState == .play }
    }

    func testPicksTheReceiversOwnPlayerAmongOtherHEOSSpeakers() {
        self.receiver.update {
            $0.heosPlayers = [(name: "Kitchen", pid: 111, ip: "192.168.1.50"), (name: "AVR", pid: -1320513458, ip: "192.0.2.1")]
        }
        self.dc.connect()

        self.waitForHEOSRegistered(transportCount: 1)
        XCTAssertEqual(self.dc.heosHandler.pid, -1320513458, "the player at the receiver's address, not the first one")
    }

    func testPicksTheReceiversPlayerByNameWhenNoAddressMatches() {
        self.receiver.update {
            $0.heosPlayers = [(name: "Kitchen", pid: 111, ip: "10.0.0.5"), (name: "Test", pid: -1320513458, ip: "10.0.0.6")]
        }
        self.dc.connect()

        self.waitForHEOSRegistered(transportCount: 1)
        XCTAssertEqual(self.dc.heosHandler.pid, -1320513458)
    }

    func testRetriesGetPlayersWhileHEOSStartsUp() {
        // Spec 2.1.1: just after the first connection, HEOS can't answer player commands yet.
        self.receiver.update { $0.heosGetPlayersFailures = 2 }
        self.dc.connect()

        self.waitForHEOSRegistered(transportCount: 1)
        XCTAssertEqual(self.heosTransports[0].sent.filter { $0 == "heos://player/get_players" }.count, 3)
    }

    func testNowPlayingWithoutAnArtistStillUpdates() {
        self.receiver.update { $0.heosArtist = nil } // a station or an input
        let updated = expectation(forNotification: .nowPlayingChanged, object: nil) { notification in
            notification.userInfo?[NowPlayingMediaNotificationKeys.song] as? String == "Didn't Cha Know"
                && notification.userInfo?[NowPlayingMediaNotificationKeys.artist] as? String == ""
        }

        self.dc.connect()

        wait(for: [updated], timeout: 3)
    }

    func testStationStandsInForAMissingArtist() {
        self.receiver.update {
            $0.heosArtist = nil
            $0.heosStation = "TuneIn"
        }
        let updated = expectation(forNotification: .nowPlayingChanged, object: nil) { notification in
            notification.userInfo?[NowPlayingMediaNotificationKeys.song] as? String == "Didn't Cha Know"
                && notification.userInfo?[NowPlayingMediaNotificationKeys.artist] as? String == "TuneIn"
        }

        self.dc.connect()

        wait(for: [updated], timeout: 3)
    }

    func testEmptyFieldsCountAsMissing() {
        // HEOS sends every field, empty when it has nothing.
        self.receiver.update {
            $0.heosArtist = ""
            $0.heosStation = "TuneIn"
        }
        let updated = expectation(forNotification: .nowPlayingChanged, object: nil) { notification in
            notification.userInfo?[NowPlayingMediaNotificationKeys.artist] as? String == "TuneIn"
        }

        self.dc.connect()

        wait(for: [updated], timeout: 3)
    }

    func testAlbumArtURLs() {
        // Internet art over https: ATS only lets plain http through on the local network.
        XCTAssertEqual(DenonHEOSHandler.albumArtURL("http://cdn-radiotime-logos.tunein.com/s1234q.png")?.absoluteString, "https://cdn-radiotime-logos.tunein.com/s1234q.png")
        XCTAssertEqual(DenonHEOSHandler.albumArtURL("http://192.168.1.10:8200/AlbumArt/12.jpg")?.absoluteString, "http://192.168.1.10:8200/AlbumArt/12.jpg")
        XCTAssertEqual(DenonHEOSHandler.albumArtURL("http://nas.local/art.jpg")?.absoluteString, "http://nas.local/art.jpg")
        XCTAssertEqual(DenonHEOSHandler.albumArtURL("https://i.scdn.co/image/ab67616d0000b273")?.absoluteString, "https://i.scdn.co/image/ab67616d0000b273")
        // Encoded like all HEOS text
        XCTAssertEqual(DenonHEOSHandler.albumArtURL("https://art.example.com/a.jpg?w=300%26h=300")?.absoluteString, "https://art.example.com/a.jpg?w=300&h=300")
        XCTAssertNil(DenonHEOSHandler.albumArtURL(""))
        XCTAssertNil(DenonHEOSHandler.albumArtURL(nil))
    }

    func testPercentEncodedTextIsDecoded() {
        self.receiver.update { $0.heosSong = "Rock %26 Roll %3D 100%25" }
        let updated = expectation(forNotification: .nowPlayingChanged, object: nil) { notification in
            notification.userInfo?[NowPlayingMediaNotificationKeys.song] as? String == "Rock & Roll = 100%"
        }

        self.dc.connect()

        wait(for: [updated], timeout: 3)
    }

    func testEventsAboutOtherPlayersAreIgnored() {
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)
        self.waitUntil("play state applied") { self.dc.heosHandler.playState == .play }
        let sentBefore = self.heosTransports[0].sent.count

        // Another HEOS speaker in the house pauses and changes track. Used to trip an assert.
        self.heosTransports[0].deliver(#"{"heos": {"command": "event/player_state_changed", "message": "pid=111&state=pause"}}"# + "\r\n")
        self.heosTransports[0].deliver(#"{"heos": {"command": "event/player_now_playing_changed", "message": "pid=111"}}"# + "\r\n")
        self.spin(0.1)
        XCTAssertEqual(self.dc.heosHandler.playState, .play)
        XCTAssertEqual(self.heosTransports[0].sent.count, sentBefore, "no now playing refresh for someone else's change")

        // Ours does.
        self.heosTransports[0].deliver(#"{"heos": {"command": "event/player_state_changed", "message": "pid=-1320513458&state=pause"}}"# + "\r\n")
        self.waitUntil("paused") { self.dc.heosHandler.playState == .pause }
    }

    func testSongProgress() {
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)
        XCTAssertNil(self.dc.heosHandler.progress)

        self.heos(#"{"heos": {"command": "event/player_now_playing_progress", "message": "pid=-1320513458&cur_pos=60000&duration=240000"}}"#)
        self.waitUntil("a quarter in") { self.dc.heosHandler.progress == 0.25 }

        // Another HEOS speaker in the house
        self.heos(#"{"heos": {"command": "event/player_now_playing_progress", "message": "pid=111&cur_pos=120000&duration=240000"}}"#)
        self.spin(0.1)
        XCTAssertEqual(self.dc.heosHandler.progress, 0.25)

        // The next song starts over
        self.heos(#"{"heos": {"command": "event/player_now_playing_changed", "message": "pid=-1320513458"}}"#)
        self.waitUntil("unknown again") { self.dc.heosHandler.progress == nil }
    }

    func testProgressNeedsADuration() {
        func fraction(_ position: String?, _ duration: String?) -> Float? {
            return SongProgress(position: position, duration: duration, date: Date())?.fraction
        }
        XCTAssertEqual(fraction("1000", "4000"), 0.25)
        XCTAssertEqual(fraction("5000", "4000"), 1)
        XCTAssertNil(fraction("5000", "0"), "a radio station")
        XCTAssertNil(fraction(nil, "4000"))
        XCTAssertNil(fraction("", ""))
    }

    func testProgressMovesOnBetweenReportsWhilePlaying() throws {
        let start = Date()
        let report = try XCTUnwrap(SongProgress(position: "10000", duration: "100000", date: start))
        XCTAssertEqual(report.moved(to: start + 5, isPlaying: true).fraction, 0.15, accuracy: 0.0001)
        XCTAssertEqual(report.moved(to: start + 5, isPlaying: false).fraction, 0.1, accuracy: 0.0001)
        XCTAssertEqual(report.moved(to: start + 500, isPlaying: true).fraction, 1)
        // Paused after 5 seconds, playing again 60 seconds later
        let resumed = report.moved(to: start + 5, isPlaying: true).moved(to: start + 65, isPlaying: false)
        XCTAssertEqual(resumed.moved(to: start + 70, isPlaying: true).fraction, 0.2, accuracy: 0.0001)
    }

    func testPauseTakesThePlayStateFromTheAnswer() {
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)
        self.waitUntil("playing") { self.dc.heosHandler.playState == .play }

        self.dc.heosHandler.setPause(connection: self.dc.heosConnection!)

        self.waitUntil("paused") { self.dc.heosHandler.playState == .pause }
        XCTAssertEqual(self.heosTransports[0].sent.last, "heos://player/set_play_state?pid=-1320513458&state=pause")
    }

    func testStationThatCantPauseIsStoppedInstead() {
        self.receiver.update { $0.heosCanPause = false }
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)
        self.waitUntil("playing") { self.dc.heosHandler.playState == .play }

        self.dc.heosHandler.setPause(connection: self.dc.heosConnection!)

        self.waitUntil("stopped") { self.dc.heosHandler.playState == .stop }
        XCTAssertEqual(Array(self.heosTransports[0].sent.suffix(2)), [
            "heos://player/set_play_state?pid=-1320513458&state=pause",
            "heos://player/set_play_state?pid=-1320513458&state=stop",
        ])
    }

    func testOddMessagesDontCrashAndPlayersChangedReadsThePlayersAgain() {
        self.dc.connect()
        self.waitForHEOSRegistered(transportCount: 1)

        // A message part without "=" used to crash (index out of range); players_changed has no message at all.
        self.heos(#"{"heos": {"command": "event/player_state_changed", "message": "pid&state"}}"#)
        self.heos(#"{"heos": {"command": " event/players_changed "}}"#)

        self.waitUntil("players read again") { self.heosTransports[0].sent.filter { $0 == "heos://player/get_players" }.count == 2 }
        XCTAssertEqual(self.dc.heosHandler.pid, -1320513458)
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
