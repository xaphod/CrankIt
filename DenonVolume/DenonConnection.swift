//
//  DenonConnection.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation

/// One session with a receiver. Sends commands one at a time, matches each to its response line, passes every line
/// received to `lineHandler` (that's how unsolicited events get parsed), and decides when the session is dead.
///
/// A connection is used once: when it closes, for whatever reason, it fails every outstanding command and calls
/// `onClosed`, and the owner makes a new one. Every command's completion is called exactly once.
///
/// Threading: state lives on `queue`. `lineHandler` runs on `queue`, before the completion of the command its line
/// answers. Completions, `onReady` and `onClosed` run on `callbackQueue`. Set `onReady` and `onClosed` before `start()`.
final class DenonConnection {
    struct Timing {
        /// How long the TCP connection may take to come up.
        var connectTimeout: TimeInterval = 5
        /// How long to wait for a command's response. The protocol says receivers answer within 200 ms.
        var commandTimeout: TimeInterval = 2
        /// How long a liveness probe may take to be answered.
        var probeTimeout: TimeInterval = 1.5
        /// The same when the app comes back to the foreground, where the user is waiting and a dead connection is likely.
        var foregroundProbeTimeout: TimeInterval = 1
        /// For queries that some receivers never answer: whatever is behind them in the queue has to wait.
        var optionalCommandTimeout: TimeInterval = 1
        /// First wait before reconnecting; doubles on each failed attempt, up to `maxReconnectDelay`.
        var reconnectDelay: TimeInterval = CONNECTION_DELAY
        var maxReconnectDelay: TimeInterval = 4

        func reconnectDelay(attempt: Int) -> TimeInterval {
            let delay = self.reconnectDelay * pow(2, Double(max(0, attempt)))
            return min(delay, self.maxReconnectDelay)
        }
    }

    enum Result {
        case response(String)
        case timedOut
        case failed(CommandError)
    }

    enum CloseReason {
        case connectFailed(Error)
        case connectTimedOut
        case closedByReceiver
        case transportFailed(Error)
        /// The receiver stopped answering: a probe got no reply at all.
        case unresponsive
        /// The owner called `cancel()`. `onClosed` is not called for this one.
        case cancelled
    }

    /// What differs between the receiver's two protocols.
    struct Dialect {
        /// Appended to every command.
        let commandTerminator: String
        /// Something the receiver always answers, used to check the connection is alive.
        let probeCommand: String

        /// The control protocol on port 23. Any receiver answers ZM?, in any power state, and its answer (ZMON or
        /// ZMOFF) is also a normal event.
        static let telnet = Dialect(commandTerminator: "\r", probeCommand: "ZM?")
        /// HEOS CLI on port 1255: JSON answers, one per line.
        static let heos = Dialect(commandTerminator: "\n", probeCommand: "heos://system/heart_beat")
    }

    static let probeCommand = Dialect.telnet.probeCommand

    var onReady: (() -> Void)?
    var onClosed: ((CloseReason) -> Void)?

    private final class Command {
        let text: String
        let data: Data
        /// nil: the first line received after sending answers it.
        let matcher: NSRegularExpression?
        let timeout: TimeInterval
        let coalesceKey: String?
        let isProbe: Bool
        /// false: completes once sent; whatever the receiver answers arrives as an event.
        let expectsResponse: Bool
        let completion: ((Result) -> Void)?
        var livenessWaiters = [(Bool) -> Void]()
        var bytesReceivedAtSend: UInt64 = 0
        var timeoutWork: DispatchWorkItem?

        init(text: String, terminator: String, matcher: NSRegularExpression?, timeout: TimeInterval, coalesceKey: String?, isProbe: Bool, expectsResponse: Bool = true, completion: ((Result) -> Void)?) {
            self.text = text
            self.data = Data((text + terminator).utf8)
            self.matcher = matcher
            self.timeout = timeout
            self.coalesceKey = coalesceKey
            self.isProbe = isProbe
            self.expectsResponse = expectsResponse
            self.completion = completion
        }
    }

    private enum State {
        case idle, connecting, ready, closed
    }

    private let transport: DenonTransport
    private let queue: DispatchQueue
    private let callbackQueue: DispatchQueue
    private let timing: Timing
    private let dialect: Dialect
    private let verbose: Bool
    private let lineHandler: (String) -> Void

    // Everything below is only touched on `queue`.
    private var state = State.idle
    private var queued = [Command]()
    private var inFlight: Command?
    private var bytesReceived: UInt64 = 0
    private var partialLine = Data()
    private var connectTimeoutWork: DispatchWorkItem?

    init(transport: DenonTransport, queue: DispatchQueue, callbackQueue: DispatchQueue = .main, timing: Timing, dialect: Dialect = .telnet, verbose: Bool = false, lineHandler: @escaping (String) -> Void) {
        self.transport = transport
        self.queue = queue
        self.callbackQueue = callbackQueue
        self.timing = timing
        self.dialect = dialect
        self.verbose = verbose
        self.lineHandler = lineHandler
    }

    func start() {
        self.queue.async {
            guard self.state == .idle else { return }
            self.state = .connecting
            self.transport.eventHandler = { [weak self] event in
                self?.handle(event)
            }
            self.transport.start(queue: self.queue)

            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.state == .connecting else { return }
                self.close(.connectTimedOut)
            }
            self.connectTimeoutWork = work
            self.queue.asyncAfter(deadline: .now() + self.timing.connectTimeout, execute: work)
        }
    }

    /// Sends `command` once the commands before it are done.
    ///
    /// - Parameters:
    ///   - pattern: Regex for the response line, matched at the start of the line. nil accepts the next line.
    ///   - expectsResponse: false sends it and moves on, completing with an empty response; whatever the receiver
    ///     answers arrives as an event.
    ///   - coalesceKey: A queued, not yet sent command with the same key is replaced by this one, and completes
    ///     with `.superseded`. Used for volume: while swiping only the latest position matters, and it must not be
    ///     dropped.
    func send(_ command: String, matching pattern: String?, expectsResponse: Bool = true, timeout: TimeInterval? = nil, coalesceKey: String? = nil, completion: ((Result) -> Void)? = nil) {
        let cmd = Command(text: command, terminator: self.dialect.commandTerminator, matcher: DenonConnection.matcher(for: pattern), timeout: timeout ?? self.timing.commandTimeout, coalesceKey: coalesceKey, isProbe: false, expectsResponse: expectsResponse, completion: completion)
        self.queue.async {
            guard self.state == .ready else {
                self.finish(cmd, with: .failed(.noStream))
                return
            }
            if let key = coalesceKey, let index = self.queued.firstIndex(where: { $0.coalesceKey == key }) {
                let replaced = self.queued[index]
                self.queued[index] = cmd
                self.finish(replaced, with: .failed(.superseded))
            } else {
                self.queued.append(cmd)
            }
            self.sendNextIfIdle()
        }
    }

    /// Asks the receiver for a sign of life, ahead of anything already queued. If nothing at all comes back within
    /// `timeout` (`probeTimeout` by default) the connection closes as `.unresponsive`. `completion` gets whether it is alive.
    func verifyLiveness(timeout: TimeInterval? = nil, completion: @escaping (Bool) -> Void) {
        self.queue.async {
            guard self.state == .ready else {
                self.callbackQueue.async { completion(false) }
                return
            }
            self.probe(timeout: timeout).livenessWaiters.append(completion)
            self.sendNextIfIdle()
        }
    }

    /// Closes the connection without calling `onClosed`. Outstanding commands fail with `.noStream`.
    func cancel() {
        self.queue.async {
            self.close(.cancelled)
        }
    }

    // MARK: - Private, on `queue`

    private func handle(_ event: DenonTransportEvent) {
        switch event {
        case .ready:
            guard self.state == .connecting else { return }
            self.state = .ready
            self.connectTimeoutWork?.cancel()
            self.connectTimeoutWork = nil
            let onReady = self.onReady
            self.callbackQueue.async { onReady?() }
        case .received(let data):
            guard self.state == .ready else { return }
            self.received(data)
        case .closedByPeer:
            self.close(.closedByReceiver)
        case .failed(let error):
            self.close(self.state == .connecting ? .connectFailed(error) : .transportFailed(error))
        }
    }

    private func received(_ data: Data) {
        self.bytesReceived += UInt64(data.count)
        self.partialLine.append(data)
        while self.state == .ready, let cr = self.partialLine.firstIndex(of: 0x0D) {
            let lineData = self.partialLine[self.partialLine.startIndex..<cr]
            self.partialLine.removeSubrange(self.partialLine.startIndex...cr)
            // Lossy decoding: a stray non-ASCII byte (a song title, say) must not cost us the whole line.
            let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            self.process(line: line)
        }
        // Only a guard against garbage without line ends: a HEOS answer (get_players in a big HEOS household) can
        // run to several KB, and arrives in pieces.
        if self.partialLine.count > 65536 {
            DLog("DenonConnection: \(self.partialLine.count) bytes without a line end, dropping them")
            self.partialLine.removeAll()
        }
    }

    private func process(line: String) {
        if self.verbose { DLog("DenonConnection <- \(line)") }
        self.lineHandler(line)
        guard let command = self.inFlight else { return }
        if let matcher = command.matcher {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard matcher.firstMatch(in: line, options: [], range: range) != nil else { return }
        }
        self.finish(command, with: .response(line))
        self.sendNextIfIdle()
    }

    private func sendNextIfIdle() {
        while self.state == .ready, self.inFlight == nil, !self.queued.isEmpty {
            let command = self.queued.removeFirst()
            if self.verbose { DLog("DenonConnection -> \(command.text)") }
            if command.expectsResponse {
                self.inFlight = command
                command.bytesReceivedAtSend = self.bytesReceived
                let work = DispatchWorkItem { [weak self, weak command] in
                    guard let self = self, let command = command else { return }
                    self.timedOut(command)
                }
                command.timeoutWork = work
                self.queue.asyncAfter(deadline: .now() + command.timeout, execute: work)
            }

            self.transport.send(command.data) { [weak self] error in
                guard let self = self, let error = error else { return }
                DLog("DenonConnection: sending \(command.text) failed - \(error)")
                self.close(.transportFailed(error))
            }

            if !command.expectsResponse {
                self.finish(command, with: .response(""))
            }
        }
    }

    private func timedOut(_ command: Command) {
        guard self.inFlight === command else { return }
        let heardNothing = self.bytesReceived == command.bytesReceivedAtSend
        DLog("DenonConnection: \(command.text) timed out\(heardNothing ? ", nothing received" : "")")

        if command.isProbe {
            if heardNothing {
                self.close(.unresponsive)
            } else {
                self.finish(command, with: .response("")) // bytes arrived, just no full line yet: it's alive
                self.sendNextIfIdle()
            }
            return
        }

        self.finish(command, with: .timedOut)
        if heardNothing {
            // Some receivers ignore some commands (Z2? without a zone 2, for one), so silence alone doesn't mean
            // the connection is dead. Ask something every receiver answers before giving up on it.
            _ = self.probe()
        }
        self.sendNextIfIdle()
    }

    /// The probe already waiting or in flight, or a new one at the front of the queue.
    private func probe(timeout: TimeInterval? = nil) -> Command {
        if let inFlight = self.inFlight, inFlight.isProbe { return inFlight }
        if let queuedProbe = self.queued.first(where: { $0.isProbe }) { return queuedProbe }
        let probe = Command(text: self.dialect.probeCommand, terminator: self.dialect.commandTerminator, matcher: nil, timeout: timeout ?? self.timing.probeTimeout, coalesceKey: nil, isProbe: true, completion: nil)
        self.queued.insert(probe, at: 0)
        return probe
    }

    private func finish(_ command: Command, with result: Result) {
        command.timeoutWork?.cancel()
        command.timeoutWork = nil
        if self.inFlight === command {
            self.inFlight = nil
        }
        let completion = command.completion
        let waiters = command.livenessWaiters
        command.livenessWaiters = []
        var isAlive = false
        if case .response = result { isAlive = true }
        self.callbackQueue.async {
            completion?(result)
            waiters.forEach { $0(isAlive) }
        }
    }

    private func close(_ reason: CloseReason) {
        guard self.state != .closed else { return }
        let wasStarted = self.state != .idle
        self.state = .closed
        DLog("DenonConnection: closing - \(reason)")
        self.connectTimeoutWork?.cancel()
        self.connectTimeoutWork = nil
        if wasStarted {
            self.transport.eventHandler = nil
            self.transport.cancel()
        }

        // Tell the owner first, so anything a failing completion does sees the connection as gone.
        if case .cancelled = reason {} else {
            let onClosed = self.onClosed
            self.callbackQueue.async { onClosed?(reason) }
        }
        self.onReady = nil
        self.onClosed = nil

        let outstanding = (self.inFlight.map { [$0] } ?? []) + self.queued
        self.inFlight = nil
        self.queued.removeAll()
        outstanding.forEach { self.finish($0, with: .failed(.noStream)) }
    }

    private static func matcher(for pattern: String?) -> NSRegularExpression? {
        guard let pattern = pattern else { return nil }
        // Anchored: responses start with their command, and "MUON.*" must not match a zone 2 "Z2MUON".
        if let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))", options: []) {
            return regex
        }
        assertionFailure("invalid response pattern \(pattern)")
        return try? NSRegularExpression(pattern: "^" + NSRegularExpression.escapedPattern(for: pattern), options: [])
    }
}
