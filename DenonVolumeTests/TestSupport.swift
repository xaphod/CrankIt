//
//  TestSupport.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation
import Network
import XCTest
@testable import DenonVolume

/// A value shared between the test thread and a connection's queue.
final class Locked<Value> {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    var wrapped: Value {
        get {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.value
        }
        set {
            self.lock.lock()
            self.value = newValue
            self.lock.unlock()
        }
    }

    func mutate<T>(_ body: (inout Value) -> T) -> T {
        self.lock.lock()
        defer { self.lock.unlock() }
        return body(&self.value)
    }
}

/// Answers commands the way a Denon receiver does.
final class FakeReceiver {
    struct State {
        var mainPower = true
        var mainVolume = 45.0
        var mainMute = false
        var source = "DVD"
        var zone2Power = true
        var zone2Volume = 40.0
        var zone2Mute = false
        /// Commands the receiver doesn't answer, like Z2? on one without a zone 2.
        var ignoredCommands = Set<String>()
        var received = [String]()
        // HEOS
        var heosPid = -1320513458
        /// Every player in the HEOS system, as get_players lists them. The first is this receiver.
        var heosPlayers = [(name: "Denon AVR-X3600H", pid: -1320513458, ip: "192.168.1.218")]
        /// get_players fails this many more times, as while the HEOS module starts up.
        var heosGetPlayersFailures = 0
        var heosPlayState = "play"
        var heosSong = "Didn't Cha Know"
        var heosArtist: String? = "Erykah Badu"
        var heosStation: String?
        /// false: like a radio station that can only play and stop.
        var heosCanPause = true
    }

    private let state = Locked(State())

    var snapshot: State {
        return self.state.wrapped
    }

    func update(_ body: (inout State) -> Void) {
        self.state.mutate(body)
    }

    func responses(to command: String) -> [String] {
        return self.state.mutate { state in
            state.received.append(command)
            return FakeReceiver.respond(to: command, state: &state)
        }
    }

    private static func respond(to command: String, state: inout State) -> [String] {
        if state.ignoredCommands.contains(command) {
            return []
        }
        if command.hasPrefix("heos://") {
            return respondHEOS(to: command, state: &state)
        }
        switch command {
        case "ZM?":
            return [state.mainPower ? "ZMON" : "ZMOFF"]
        case "PW?":
            return [state.mainPower || state.zone2Power ? "PWON" : "PWSTANDBY"]
        case "Z2?":
            return [state.zone2Power ? "Z2ON" : "Z2OFF", "Z2NET", "Z2" + format(state.zone2Volume), "SVON"]
        case "MV?":
            return ["MV" + format(state.mainVolume), "MVMAX 98"]
        case "MU?":
            return [state.mainMute ? "MUON" : "MUOFF"]
        case "Z2MU?":
            return [state.zone2Mute ? "Z2MUON" : "Z2MUOFF"]
        case "SI?":
            return ["SI" + state.source]
        case "MS?":
            return ["MSSTEREO"]
        case "PSMULTEQ: ?":
            return ["PSMULTEQ:AUDYSSEY"]
        case "MUON", "MUOFF":
            state.mainMute = command == "MUON"
            return [command]
        case "ZMON", "ZMOFF":
            state.mainPower = command == "ZMON"
            return [command]
        case "Z2ON", "Z2OFF":
            state.zone2Power = command == "Z2ON"
            return [command]
        default:
            if command.hasPrefix("MV"), let volume = parseVolume(command.dropFirst(2)) {
                state.mainVolume = volume
                return ["MV" + format(volume), "MVMAX 98"]
            }
            if command.hasPrefix("Z2"), let volume = parseVolume(command.dropFirst(2)) {
                state.zone2Volume = volume
                return ["Z2" + format(volume)]
            }
            return []
        }
    }

    private static func respondHEOS(to command: String, state: inout State) -> [String] {
        let pid = state.heosPid
        func heos(_ name: String, _ message: String, payload: String? = nil) -> String {
            let head = #"{"heos": {"command": "\#(name)", "result": "success", "message": "\#(message)"}"#
            return head + (payload.map { #", "payload": \#($0)"# } ?? "") + "}"
        }
        switch command {
        case "heos://system/heart_beat":
            return [heos("system/heart_beat", "")]
        case "heos://player/get_players":
            if state.heosGetPlayersFailures > 0 {
                state.heosGetPlayersFailures -= 1
                return [#"{"heos": {"command": "player/get_players", "result": "fail", "message": "eid=13&text=Processing previous command"}}"#]
            }
            let players = state.heosPlayers.map { #"{"name": "\#($0.name)", "pid": \#($0.pid), "model": "HEOS", "version": "3.34.410", "ip": "\#($0.ip)", "network": "wifi", "lineout": 0}"# }
            return [heos("player/get_players", "", payload: "[" + players.joined(separator: ", ") + "]")]
        case "heos://player/get_now_playing_media?pid=\(pid)":
            let artist = state.heosArtist.map { #""artist": "\#($0)", "# } ?? ""
            let station = state.heosStation.map { #""station": "\#($0)", "# } ?? ""
            return [heos("player/get_now_playing_media", "pid=\(pid)", payload: #"{"type": "station", "song": "\#(state.heosSong)", "album": "Mama's Gun", \#(artist)\#(station)"image_url": "", "mid": "1", "qid": 1, "sid": 4}"#)]
        case "heos://system/register_for_change_events?enable=on":
            return [heos("system/register_for_change_events", "enable=on")]
        case "heos://player/get_play_state?pid=\(pid)":
            return [heos("player/get_play_state", "pid=\(pid)&state=\(state.heosPlayState)")]
        case "heos://player/set_play_state?pid=\(pid)&state=play", "heos://player/set_play_state?pid=\(pid)&state=pause", "heos://player/set_play_state?pid=\(pid)&state=stop":
            let newState = String(command.split(separator: "=").last ?? "")
            if newState == "pause" && !state.heosCanPause {
                return [#"{"heos": {"command": "player/set_play_state", "result": "fail", "message": "eid=15&text=Option not supported&pid=\#(pid)&state=pause"}}"#]
            }
            state.heosPlayState = newState
            return [heos("player/set_play_state", "pid=\(pid)&state=\(newState)")]
        default:
            return []
        }
    }

    static func format(_ volume: Double) -> String {
        if volume.rounded() == volume {
            return String(format: "%02d", Int(volume))
        }
        return String(format: "%02d5", Int(volume))
    }

    private static func parseVolume(_ text: Substring) -> Double? {
        guard (2...3).contains(text.count), text.allSatisfy({ $0.isNumber }), let number = Double(text) else { return nil }
        return text.count == 3 ? number / 10 : number
    }
}

/// An in-memory transport. By default it connects as soon as it is started and answers through `receiver`; a test
/// can instead drive it by hand.
final class FakeTransport: DenonTransport {
    var eventHandler: ((DenonTransportEvent) -> Void)?

    let receiver: FakeReceiver
    private let settings = Locked((connectsAutomatically: true, isResponsive: true, sendError: Error?.none, failureOnStart: Error?.none, responseTerminator: "\r"))
    private let record = Locked((sent: [String](), rawSent: [Data](), cancelCount: 0, isStarted: false))
    private let startedQueue = Locked(DispatchQueue?.none)

    private var queue: DispatchQueue? {
        return self.startedQueue.wrapped
    }

    init(receiver: FakeReceiver = FakeReceiver()) {
        self.receiver = receiver
    }

    /// Becomes ready on `start`. false: stays connecting until `becomeReady()` or `fail()`.
    var connectsAutomatically: Bool {
        get { return self.settings.wrapped.connectsAutomatically }
        set { self.settings.mutate { $0.connectsAutomatically = newValue } }
    }

    /// false: sends succeed but nothing ever comes back, as on a connection the receiver has silently dropped.
    var isResponsive: Bool {
        get { return self.settings.wrapped.isResponsive }
        set { self.settings.mutate { $0.isResponsive = newValue } }
    }

    var sendError: Error? {
        get { return self.settings.wrapped.sendError }
        set { self.settings.mutate { $0.sendError = newValue } }
    }

    /// What ends each line of an answer: "\r" for telnet, "\r\n" for HEOS.
    var responseTerminator: String {
        get { return self.settings.wrapped.responseTerminator }
        set { self.settings.mutate { $0.responseTerminator = newValue } }
    }

    /// Fails as soon as it is started, like a receiver refusing the connection.
    var failureOnStart: Error? {
        get { return self.settings.wrapped.failureOnStart }
        set { self.settings.mutate { $0.failureOnStart = newValue } }
    }

    /// Commands sent, without their terminator.
    var sent: [String] {
        return self.record.wrapped.sent
    }

    /// Exactly the bytes sent, terminator included.
    var rawSent: [Data] {
        return self.record.wrapped.rawSent
    }

    var cancelCount: Int {
        return self.record.wrapped.cancelCount
    }

    var isStarted: Bool {
        return self.record.wrapped.isStarted
    }

    func start(queue: DispatchQueue) {
        self.startedQueue.wrapped = queue
        self.record.mutate { $0.isStarted = true }
        if let error = self.failureOnStart {
            queue.async { self.eventHandler?(.failed(error)) }
        } else if self.connectsAutomatically {
            queue.async { self.eventHandler?(.ready) }
        }
    }

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        let command = String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
        self.record.mutate {
            $0.sent.append(command)
            $0.rawSent.append(data)
        }
        let settings = self.settings.wrapped
        self.queue?.async {
            completion(settings.sendError)
            guard settings.sendError == nil, settings.isResponsive else { return }
            let lines = self.receiver.responses(to: command)
            guard !lines.isEmpty else { return }
            self.eventHandler?(.received(Data(lines.map { $0 + settings.responseTerminator }.joined().utf8)))
        }
    }

    func cancel() {
        self.record.mutate { $0.cancelCount += 1 }
        self.eventHandler = nil
    }

    // Driving it by hand. Events arrive on the connection's queue, like NWConnection's.

    func becomeReady() {
        self.queue?.async { self.eventHandler?(.ready) }
    }

    func deliver(_ text: String) {
        self.queue?.async { self.eventHandler?(.received(Data(text.utf8))) }
    }

    func closeByPeer() {
        self.queue?.async { self.eventHandler?(.closedByPeer) }
    }

    func fail(_ error: Error = POSIXError(.ECONNRESET)) {
        self.queue?.async { self.eventHandler?(.failed(error)) }
    }

    /// Whether anything can still deliver events to the connection. Read on the connection's queue.
    var hasEventHandler: Bool {
        return self.queue?.sync { self.eventHandler != nil } ?? (self.eventHandler != nil)
    }
}

/// A receiver on the loopback interface, for tests of the real Network.framework transport.
final class FakeDenonServer {
    let receiver = FakeReceiver()
    private let queue = DispatchQueue(label: "FakeDenonServer")
    private let listener: NWListener
    private var connections = [NWConnection]() // on queue
    private var responsive = true // on queue
    private var accepted = 0 // on queue

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        self.listener = try NWListener(using: parameters, on: .any)

        let ready = DispatchSemaphore(value: 0)
        self.listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        self.listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        self.listener.start(queue: self.queue)
        guard ready.wait(timeout: .now() + 5) == .success, self.listener.port != nil else {
            self.listener.cancel()
            throw POSIXError(.EADDRNOTAVAIL)
        }
    }

    var port: UInt16 {
        return self.listener.port?.rawValue ?? 0
    }

    /// false: keeps the connection open but stops answering, like a receiver whose network went away.
    var isResponsive: Bool {
        get { return self.queue.sync { self.responsive } }
        set { self.queue.sync { self.responsive = newValue } }
    }

    var acceptedCount: Int {
        return self.queue.sync { self.accepted }
    }

    /// Closes every client connection, as a receiver does when it hangs up.
    func disconnectClients() {
        self.queue.sync {
            self.connections.forEach { $0.cancel() }
            self.connections.removeAll()
        }
    }

    func stop() {
        self.queue.sync {
            self.listener.cancel()
            self.connections.forEach { $0.cancel() }
            self.connections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        self.accepted += 1
        self.connections.append(connection)
        connection.start(queue: self.queue)
        self.receive(on: connection, buffer: "")
    }

    private func receive(on connection: NWConnection, buffer: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var buffer = buffer
            if let data = data {
                buffer += String(decoding: data, as: UTF8.self)
            }
            while let cr = buffer.firstIndex(of: "\r") {
                let command = String(buffer[..<cr])
                buffer = String(buffer[buffer.index(after: cr)...])
                let lines = self.receiver.responses(to: command)
                if self.responsive, !lines.isEmpty {
                    connection.send(content: Data(lines.map { $0 + "\r" }.joined().utf8), completion: .contentProcessed { _ in })
                }
            }
            if error == nil, !isComplete {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }
}

extension DenonConnection.Result {
    var response: String? {
        if case .response(let line) = self { return line }
        return nil
    }

    var isTimedOut: Bool {
        if case .timedOut = self { return true }
        return false
    }

    var isSuperseded: Bool {
        if case .failed(.superseded) = self { return true }
        return false
    }

    var isNoStream: Bool {
        if case .failed(.noStream) = self { return true }
        return false
    }
}

extension DenonConnection.CloseReason {
    var name: String {
        switch self {
        case .connectFailed: return "connectFailed"
        case .connectTimedOut: return "connectTimedOut"
        case .closedByReceiver: return "closedByReceiver"
        case .transportFailed: return "transportFailed"
        case .unresponsive: return "unresponsive"
        case .cancelled: return "cancelled"
        }
    }
}

extension XCTestCase {
    /// Runs the main run loop until `condition` holds, so main-queue callbacks are delivered meanwhile.
    func waitUntil(_ description: String, timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting until \(description)", file: file, line: line)
                return
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    /// Lets `seconds` pass with the main run loop running, to check that something does not happen.
    func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
