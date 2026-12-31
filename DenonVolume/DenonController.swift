//
//  DenonController.swift
//  DenonVolume
//
//  Created by Tim Carr on 4/29/20.
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit
import MediaPlayer
import Network

typealias CommandStringResponseBlock = ((String?, CommandError?)->Void)?
typealias CommandDoubleResponseBlock = ((Double?, CommandError?)->Void)?
typealias CommandNoResponseBlock = ((CommandError?)->Void)?
typealias CommandBoolResponseBlock = ((Bool?, CommandError?)->Void)?

enum CommandError : Error {
    case noDenon
    case noStream
    case noDataReturned
    case dataReturnedNotUnderstood
    case invalidInput
    case cannotChangeVolumeWhileMuted
    case tryAgain
    /// A newer command of the same kind (a newer volume while swiping) replaced this one before it was sent.
    case superseded
    case streamError(Error)
}

protocol DenonSetting {
    init?(str: String)
    var displayLong: String { get }
    var displayShort: String { get }
    var code: String { get }
    func setValue(denon: DenonController?, _ completionBlock: CommandNoResponseBlock)
}

class DenonController {
    #if DEBUG
    let verbose = true
    #else
    let verbose = false
    #endif

    typealias TransportFactory = (_ host: String, _ port: UInt16, _ timing: DenonConnection.Timing) -> DenonTransport

    lazy var heosHandler = DenonHEOSHandler.init(dc: self)

    weak var hvc: HomeViewController?

    var maxAllowedSafeVolume: Double {
        get { UserDefaults.standard.value(forKey: "dc.maximumVolume") as? Double ?? 80.0 }
        set { UserDefaults.standard.set(newValue, forKey: "dc.maximumVolume") }
    }

    // min instead of 0. Reduce the range by this much to make it more sensitive
    var minimumVolume: Double {
        get { UserDefaults.standard.value(forKey: "dc.minimumVolume") as? Double ?? 30.0 }
        set { UserDefaults.standard.set(newValue, forKey: "dc.minimumVolume")}
    }

    /// A volume typed into the settings: 0...98, in steps of 0.5. Accepts a decimal comma, which is what the
    /// decimal keypad offers in many locales.
    static func volumeSetting(from text: String?) -> Double? {
        guard let text = text?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."),
              let value = Double(text)?.round(nearest: 0.5),
              (0...98).contains(value)
        else {
            return nil
        }
        return value
    }

    var lastEQ: MultiEQSetting?
    var lastPower: Bool? {
        didSet {
            DLog("main zone power -> \(String(describing: lastPower))")

            // first run
            if self.lastPower == true, !UserDefaults.standard.bool(forKey: "hvc.firstRun200") {
                UserDefaults.standard.set(true, forKey: "hvc.firstRun200")
                self.hvc?.showTips()
            }
        }
    }
    var lastVolume: Double?
    /// A zone's volume where the phone's volume slider would show it: the minimum volume is 0, the limit 1.
    /// Clamped, since the phone's slider can't go beyond either end, while the receiver can (a preset above the
    /// limit, listening below the minimum).
    func volumeBetween0and1(isZone2: Bool) -> Double? {
        guard let volume = isZone2 ? self.zone2Volume : self.lastVolume, self.maxAllowedSafeVolume > self.minimumVolume else {
            return nil
        }
        let value = (volume - self.minimumVolume) / (self.maxAllowedSafeVolume - self.minimumVolume)
        return min(1, max(0, value))
    }
    var lastMute: Bool?
    var lastSource: InputSourceSetting? {
        didSet {
            let str = self.receiver.device.friendlyName ?? self.receiver.device.manufacturer
            AudioController.shared.title = "\(str) - \(self.lastSource?.displayLong ?? "")"
            self.hvc?.updateSource(source: self.lastSource, isZone2: false)
        }
    }
    var lastSurroundMode: String?
    var volumeMax = 98.0 {
        didSet {
            guard self.volumeMax != oldValue else { return } // it comes with every volume answer
            if self.verbose == true { DLog("Setting volumeMax to \(self.volumeMax)") }
            self.hvc?.updateVolume(self.lastVolume, isZone2: false)
            self.hvc?.updateVolume(self.zone2Volume, isZone2: true)
        }
    }
    let host: String
    let port: UInt16
    let heosPort: UInt16
    let receiver: Receiver
    var demoMode = false
    /// Set to false when the UI goes away, so nothing reconnects behind its back.
    var canReconnect = true
    /// True from the moment the TCP connection is up until it is found closed. Main thread only.
    private(set) var isConnected = false

    private let queue = DispatchQueue.init(label: "com.solodigitalis.denonVolume")
    private let timing: DenonConnection.Timing
    private let transportFactory: TransportFactory
    private var connection: DenonConnection?
    /// HEOS: now playing and the transport controls. Main thread only.
    private(set) var heosConnection: DenonConnection?
    /// Whether the current HEOS connection got as far as connecting: only then does this receiver have HEOS.
    private var heosConnectionWasReady = false
    private var heosReconnectWork: DispatchWorkItem?
    private var heosReconnectAttempt = 0
    /// Bumped by every connect(), so work started for an earlier connection can tell it is stale.
    private var connectionGeneration = 0
    private var reconnectWork: DispatchWorkItem?
    private var reconnectAttempt = 0

    var zone2Power: Bool? {
        didSet {
            DLog("zone2Power -> \(String(describing: zone2Power))")
        }
    }
    var zone2Volume: Double?
    var zone2Source: InputSourceSetting? {
        didSet {
            self.hvc?.updateSource(source: self.zone2Source, isZone2: true)
        }
    }
    var zone2Mute: Bool?
    /// Whether the receiver has said anything about zone 2. Receivers without one ignore zone 2 queries, and each
    /// would wait out the command timeout. Main thread only.
    private(set) var hasZone2 = false
    private var isRereadingMuteState = false
    /// The state of a new connection is being read: what's still unknown is on its way.
    private(set) var isLoadingState = false
    /// The state has been read before, on this connection or an earlier one.
    private(set) var hasLoadedState = false
    private var isMainVolumeCurrent = false
    private var isZone2VolumeCurrent = false
    /// Whether the receiver has reported the zone's volume on this connection. If not, the last known one may be
    /// long out of date, and no volume to set may be worked out from it.
    func isVolumeCurrent(isZone2: Bool) -> Bool {
        return self.demoMode || (isZone2 ? self.isZone2VolumeCurrent : self.isMainVolumeCurrent)
    }
    private var connectStarted = Date.distantPast
    private var enteredForeground = Date.distantPast
    /// Tells when the network comes back. Only for real connections.
    private let pathMonitor: NWPathMonitor?

    init(receiver: Receiver, port: UInt16 = 23, heosPort: UInt16 = 1255, timing: DenonConnection.Timing = .init(), transportFactory: TransportFactory? = nil) {
        DLog("DC INIT: ipAddress = \(receiver.ipAddress!)")
        self.host = receiver.ipAddress!
        self.port = port
        self.heosPort = heosPort
        self.receiver = receiver
        self.timing = timing
        self.pathMonitor = transportFactory == nil ? NWPathMonitor() : nil
        self.transportFactory = transportFactory ?? { host, port, timing in
            NWConnectionTransport(host: host, port: port, connectTimeout: timing.connectTimeout)
        }
        var wasSatisfied = true
        self.pathMonitor?.pathUpdateHandler = { [weak self] path in
            let isSatisfied = path.status == .satisfied
            if isSatisfied, !wasSatisfied {
                self?.networkCameBack()
            }
            wasSatisfied = isSatisfied
        }
        self.pathMonitor?.start(queue: .main)
    }

    init(demoMode: Bool) {
        self.host = ""
        self.port = 23
        self.heosPort = 1255
        self.demoMode = true
        self.receiver = Receiver.init(ipAddress: "0.0.0.0", device: Receiver.Device.init(friendlyName: "Demo mode", manufacturer: "Demo", modelDescription: nil, modelName: nil, modelNumber: nil))
        self.timing = .init()
        self.pathMonitor = nil
        self.transportFactory = { _, _, _ in fatalError("no transport in demo mode") }
    }

    deinit {
        self.pathMonitor?.cancel()
        self.reconnectWork?.cancel()
        self.heosReconnectWork?.cancel()
        self.connection?.cancel()
        self.heosConnection?.cancel()
        DLog("DC DEINIT")
    }

    struct InitialState {
        var poweredOn: Bool
        var isMuted: Bool?
        var volume: Double?
        var source: InputSourceSetting?
    }

    typealias ConnectCompletionBlock = ((InitialState?)->Void)?

    // MARK: - Connection lifecycle

    /// Opens a new connection, replacing any current one. Once it is up and the receiver's state has been read,
    /// `hvc.initialStateLoaded` is called; that happens again after every automatic reconnect.
    func connect() {
        DLog("DenonController: connect()")
        guard !self.demoMode else {
            self.hvc?.initialStateLoaded(self.demoModeInitialState())
            return
        }

        self.reconnectWork?.cancel()
        self.reconnectWork = nil
        // The old connection can't call back once replaced: its callbacks check that they're still current.
        self.connection?.cancel()
        self.connectionGeneration += 1
        self.connectStarted = Date()
        self.isLoadingState = false
        self.isMainVolumeCurrent = false
        self.isZone2VolumeCurrent = false
        if self.isConnected {
            self.isConnected = false
            self.hvc?.connectionStateChanged(isConnected: false)
        }

        let connection = DenonConnection(transport: self.transportFactory(self.host, self.port, self.timing), queue: self.queue, timing: self.timing, verbose: self.verbose) { [weak self] line in
            _ = self?.parseResponseHelper(line: line)
        }
        connection.onReady = { [weak self, weak connection] in
            guard let self = self, let connection = connection else { return }
            self.connectionDidBecomeReady(connection)
        }
        connection.onClosed = { [weak self, weak connection] reason in
            guard let self = self, let connection = connection else { return }
            self.connection(connection, didCloseWith: reason)
        }
        self.connection = connection
        connection.start()
        self.connectHEOS()
    }

    /// HEOS is best effort: receivers without it refuse the connection. So it opens along with the telnet
    /// connection and when the app comes back to the foreground, and is only retried on its own after it has
    /// worked once.
    private func connectHEOS() {
        self.heosReconnectWork?.cancel()
        self.heosReconnectWork = nil
        self.heosConnectionWasReady = false
        self.heosConnection?.cancel()
        let heosHandler = self.heosHandler // created here, on the main thread, not lazily on the connection's queue
        weak var weakConnection: DenonConnection?
        let connection = DenonConnection(transport: self.transportFactory(self.host, self.heosPort, self.timing), queue: self.queue, timing: self.timing, dialect: .heos, verbose: self.verbose) { [weak heosHandler] line in
            guard let connection = weakConnection else { return }
            _ = heosHandler?.parseResponseHelper(line: line, connection: connection)
        }
        weakConnection = connection
        connection.onReady = { [weak self, weak connection] in
            guard let self = self, let connection = connection, connection === self.heosConnection else { return }
            self.heosConnectionWasReady = true
            self.heosHandler.heosConnected(connection: connection)
        }
        connection.onClosed = { [weak self, weak connection] reason in
            guard let self = self, let connection = connection, connection === self.heosConnection else { return }
            DLog("DC HEOS connection closed: \(reason)")
            self.heosConnection = nil
            if self.heosConnectionWasReady {
                self.scheduleHEOSReconnect() // this receiver has HEOS: get it back
            }
        }
        self.heosConnection = connection
        connection.start()
    }

    private func scheduleHEOSReconnect() {
        guard self.canReconnect, self.heosReconnectWork == nil else { return }
        let delay = self.reconnectDelay(attempt: self.heosReconnectAttempt)
        self.heosReconnectAttempt += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.heosReconnectWork = nil
            guard self.canReconnect, self.isConnected, self.heosConnection == nil else { return }
            self.connectHEOS()
        }
        self.heosReconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Like the telnet connection, HEOS may have died while the app was away. Reopen it if it's gone; otherwise
    /// make sure it still answers, then ask what's playing now.
    private func refreshHEOS() {
        self.heosReconnectAttempt = 0
        guard let heos = self.heosConnection else {
            self.connectHEOS()
            return
        }
        // A dead one closes itself, and onClosed reopens it.
        heos.verifyLiveness(timeout: self.timing.foregroundProbeTimeout) { [weak self, weak heos] isAlive in
            guard let self = self, isAlive, let heos = heos, heos === self.heosConnection else { return }
            self.heosHandler.getNowPlayingMedia(connection: heos)
        }
    }

    func disconnect() {
        DLog("DC disconnect()")
        self.reconnectWork?.cancel()
        self.reconnectWork = nil
        self.heosReconnectWork?.cancel()
        self.heosReconnectWork = nil
        guard !self.demoMode else {
            return
        }
        self.heosConnection?.cancel()
        self.heosConnection = nil
        guard let connection = self.connection else {
            return
        }
        connection.cancel()
        self.connection = nil
        self.isConnected = false
    }

    /// Call when the app comes back to the foreground.
    ///
    /// After a while in the background the connection may be dead without iOS having told us: the receiver went to
    /// standby with its network off, Wi-Fi dropped, or the socket was reclaimed while the app was suspended. A live
    /// connection answers the probe within milliseconds, so this costs nothing; a dead one is replaced straight
    /// away instead of leaving the slider stuck.
    func applicationDidBecomeActive() {
        guard !self.demoMode, self.canReconnect else { return }
        self.enteredForeground = Date()
        self.reconnectAttempt = 0
        guard let connection = self.connection else {
            DLog("DC became active while disconnected: reconnecting now")
            self.connect()
            return
        }
        guard self.isConnected else {
            // Still connecting. A try from before the app went away may be stuck, and would have to time out first.
            if abs(self.connectStarted.timeIntervalSinceNow) > 1 {
                self.connect()
            }
            return
        }
        connection.verifyLiveness(timeout: self.timing.foregroundProbeTimeout) { [weak self, weak connection] isAlive in
            guard let self = self, isAlive, let connection = connection, connection === self.connection else { return }
            self.readVolume()
        }
        self.refreshHEOS()
    }

    private func connectionDidBecomeReady(_ connection: DenonConnection) {
        guard connection === self.connection else { return }
        DLog("DC connected")
        self.isConnected = true
        self.isLoadingState = true
        self.hvc?.connectionStateChanged(isConnected: true)
        self.loadInitialState(generation: self.connectionGeneration)
    }

    private func connection(_ connection: DenonConnection, didCloseWith reason: DenonConnection.CloseReason) {
        guard connection === self.connection else { return }
        DLog("DC connection closed: \(reason)")
        self.connection = nil
        self.isConnected = false
        self.isLoadingState = false
        self.isMainVolumeCurrent = false
        self.isZone2VolumeCurrent = false
        self.hvc?.connectionStateChanged(isConnected: false)
        self.scheduleReconnect()
    }

    /// The first try after coming back to the foreground doesn't wait: the old connection died while we were away,
    /// which says nothing about the receiver.
    private func reconnectDelay(attempt: Int) -> TimeInterval {
        if attempt == 0, abs(self.enteredForeground.timeIntervalSinceNow) < 3 {
            return 0
        }
        return self.timing.reconnectDelay(attempt: attempt)
    }

    /// Don't sit out the wait before the next try, which may have grown to seconds while there was no network.
    private func networkCameBack() {
        guard self.canReconnect, self.connection == nil, self.reconnectWork != nil else { return }
        DLog("DC network is back: reconnecting now")
        self.reconnectAttempt = 0
        self.connect()
    }

    private func scheduleReconnect() {
        guard self.canReconnect, !self.demoMode, self.reconnectWork == nil else { return }
        let delay = self.reconnectDelay(attempt: self.reconnectAttempt)
        self.reconnectAttempt += 1
        DLog("DC reconnecting in \(delay)s (attempt \(self.reconnectAttempt))")
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.reconnectWork = nil
            guard self.canReconnect, self.connection == nil else { return }
            self.connect()
        }
        self.reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func loadInitialState(generation: Int, attempt: Int = 1) {
        self.readPowerState() { [weak self] (power, _) in
            guard let self = self, generation == self.connectionGeneration, self.isConnected else { return }
            guard let power = power else {
                // Unanswered. If the receiver is really gone the liveness probe closes the connection and we
                // reconnect; otherwise ask again.
                guard attempt < 3 else {
                    DLog("DC loadInitialState: no power state after \(attempt) attempts")
                    self.isLoadingState = false
                    self.hvc?.stateLoadingFailed()
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.loadInitialState(generation: generation, attempt: attempt + 1)
                }
                return
            }
            guard power else {
                // Whether everything is off depends on zone 2.
                self.readZone2State { [weak self] in
                    guard let self = self, generation == self.connectionGeneration, self.isConnected else { return }
                    self.isLoadingState = false
                    self.initialStateLoaded(InitialState.init(poweredOn: false, isMuted: nil, volume: nil))
                }
                return
            }
            self.getInitialState(powerState: power) { [weak self] state in
                guard let self = self, generation == self.connectionGeneration else { return }
                guard let state = state else {
                    self.isLoadingState = false
                    self.hvc?.stateLoadingFailed()
                    return
                }
                self.initialStateLoaded(state)
            }
        }
    }

    private func initialStateLoaded(_ state: InitialState) {
        // Only now do we know the connection really works, so only now reset the backoff. A receiver that accepts
        // and then hangs up straight away must not be retried in a tight loop.
        self.reconnectAttempt = 0
        self.hasLoadedState = true
        self.hvc?.connectionStateChanged(isConnected: true)
        self.hvc?.initialStateLoaded(state)
    }

    // MARK: - Commands

    private func demoModeInitialState() -> InitialState {
        self.lastSource = .init(input: .dvd, isZone2: false)
        self.lastMute = false
        self.lastEQ = .init(eq: .audyssey)
        self.lastPower = true
        self.lastVolume = 50
        self.lastSurroundMode = "STEREO"
        self.hvc?.connectionStateChanged(isConnected: true)
        self.hvc?.updateSurroundMode()
        return InitialState.init(poweredOn: true, isMuted: false, volume: 50, source: self.lastSource)
    }

    fileprivate func getInitialState(powerState: Bool, attempt: Int = 1, _ completionBlock: ConnectCompletionBlock) {
        guard !self.demoMode else {
            completionBlock?(self.demoModeInitialState())
            return
        }

        if self.verbose {
            DLog("getInitialState() - readVolume, readMuteState, readSourceState")
        }
        self.readVolume() { (_) in
            self.readMainMuteState { (_) in
                self.readSourceState { (_) in
                    if let vol = self.lastVolume, let muted = self.lastMute, let source = self.lastSource {
                        self.hvc?.connectionStateChanged(isConnected: true)
                        completionBlock?(InitialState.init(poweredOn: powerState, isMuted: muted, volume: vol, source: source))

                        // after completionBlock, cuz we don't wanna wait for it
                        self.readRemainingState()
                        return
                    }
                    if self.isConnected, attempt <= 3 {
                        DLog("DC getInitialState: failed, still connected, will retry...")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                            self?.getInitialState(powerState: powerState, attempt: attempt+1, completionBlock)
                        }
                        return
                    }
                    DLog("DC getInitialState: failing out after \(attempt) attempts")
                    completionBlock?(nil)
                }
            }
        }
    }

    /// What the main zone's controls don't need, and some receivers don't answer.
    private func readRemainingState() {
        let generation = self.connectionGeneration
        let readRest: () -> Void = { [weak self] in
            self?.readZone2State {
                self?.readMultiEQState { _ in
                    guard let self = self, generation == self.connectionGeneration else { return }
                    self.isLoadingState = false
                    self.hvc?.stateFullyLoaded()
                }
            }
        }
        self.issueCommand("MS?", responseLineRegex: "MS.+", timeoutTime: self.timing.optionalCommandTimeout, timeoutBlock: readRest) { (_, _) in
            readRest()
        }
    }

    func readMultiEQState(_ completionBlock: CommandNoResponseBlock = nil) {
        guard !self.demoMode else {
            completionBlock?(nil)
            return
        }

        self.issueCommand("PSMULTEQ: ?", responseLineRegex: "PSMULTEQ:.+", timeoutTime: self.timing.optionalCommandTimeout, timeoutBlock: {
            completionBlock?(.tryAgain)
        }) { (str, err) in
            guard let _ = str else {
                completionBlock?(err ?? CommandError.noDataReturned)
                return
            }
            completionBlock?(nil)
        }
    }

    func readSourceState(_ completionBlock: CommandNoResponseBlock = nil) {
        guard !self.demoMode else {
            completionBlock?(nil)
            return
        }

        self.issueCommand("SI?", responseLineRegex: "SI.+", timeoutBlock: {
            completionBlock?(.tryAgain)
        }) { (str, err) in
            guard let _ = str else {
                completionBlock?(err ?? CommandError.noDataReturned)
                return
            }
            completionBlock?(nil)
        }
    }

    func readPowerAndZ2State(_ completionBlock: CommandBoolResponseBlock = nil) {
        self.readPowerState { [weak self] (power, err) in
            guard let self = self, !self.demoMode, power != nil else {
                completionBlock?(power, err)
                return
            }
            self.readZone2State {
                completionBlock?(power, err)
            }
        }
    }

    /// The main zone's power.
    private func readPowerState(_ completionBlock: CommandBoolResponseBlock) {
        guard !self.demoMode else {
            completionBlock?(true, nil)
            return
        }

        self.issueCommand("ZM?", responseLineRegex: #"(ZMON)|(ZMOFF)|(PWSTANDBY)"#, timeoutBlock: {
            completionBlock?(self.lastPower, nil)
        }) { (pwstr, err) in
            guard let pwstr = pwstr else {
                completionBlock?(nil, err ?? CommandError.noDataReturned)
                return
            }

            if pwstr.hasPrefix("ZMON") {
                self.lastPower = true
                completionBlock?(true, nil)
            } else if pwstr.hasPrefix("ZMOFF") || pwstr.hasPrefix("PWSTANDBY") {
                self.lastPower = false
                completionBlock?(false, nil)
            } else {
                completionBlock?(nil, .dataReturnedNotUnderstood)
            }
        }
    }

    /// Zone 2's power, source and volume, then whether it's muted. Receivers without a zone 2 don't answer.
    private func readZone2State(_ completion: @escaping () -> Void) {
        // these are processed as events in parseResponseHelper() below
        // PW? actually does yield Z2ON when zone 2 is on, but, Z2? gets the rest of the zone2 info; example response:
        /*
         Z2ON
         Z2NET
         Z201
         SVON
         */
        // Note: Z201 means "zone 2 volume is currently set to 01"
        self.issueCommand("Z2?", responseLineRegex: "Z2.+", timeoutTime: self.timing.optionalCommandTimeout, timeoutBlock: completion) { (str, _) in
            guard str != nil else {
                completion()
                return
            }
            self.readZone2MuteState(completion)
        }
    }

    private func readZone2MuteState(_ completion: @escaping () -> Void) {
        // The response is handled in parseResponseHelper() below. Not just any line will do: MVMAX still follows an
        // earlier answer.
        self.issueCommand("Z2MU?", responseLineRegex: #"(Z2MU.+)|(PVOFF)"#, timeoutTime: self.timing.optionalCommandTimeout, timeoutBlock: completion) { (_, _) in
            completion()
        }
    }

    func setPowerToStandby() {
        self.issueCommand("PWSTANDBY", responseLineRegex: #"PWSTANDBY.*"#, timeoutBlock: {
        }) { (_, _) in
        }
    }

    func togglePowerState(isZone2: Bool, _ completionBlock: ConnectCompletionBlock = nil) {
        guard !self.demoMode else {
            self.lastPower = !(self.lastPower!)
            completionBlock?(nil)
            return
        }

        // Only the zone being toggled: a receiver without zone 2 never tells us zone 2's power.
        guard let powerState = isZone2 ? self.zone2Power : self.lastPower else {
            self.readPowerAndZ2State()
            completionBlock?(nil)
            return
        }

        // Turning OFF
        if powerState {
            self.issueCommand(isZone2 ? "Z2OFF" : "ZMOFF", responseLineRegex: isZone2 ? #"Z2OFF.*"# :  #"ZMOFF.*"#, timeoutBlock: {
                completionBlock?(nil)
            }) { (str, error) in
                guard str != nil else {
                    completionBlock?(nil) // not sent: it's still on
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + CONNECTION_DELAY) { [weak self] in
                    guard let self = self else { return }
                    if isZone2 {
                        self.zone2Power = !powerState
                    } else {
                        self.lastPower = !powerState
                    }
                    completionBlock?(InitialState.init(poweredOn: !powerState, isMuted: nil, volume: nil))
                }
            }
            return
        }

        // Turning ON
        self.issueCommand(isZone2 ? "Z2ON" : "ZMON", responseLineRegex: isZone2 ? #"Z2ON.*"# : #"ZMON.*"#, timeoutTime: 3.9, timeoutBlock: {
            completionBlock?(nil)
        }) { (str, error) in
            guard let _ = str else {
                completionBlock?(nil)
                return
            }
            if isZone2 {
                self.zone2Power = !powerState
            } else {
                self.lastPower = !powerState
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                self?.getInitialState(powerState: !powerState, completionBlock)
            }
        }
    }

    func readMuteState(_ completionBlock: CommandNoResponseBlock = nil) {
        self.readMainMuteState { (err) in
            guard err == nil, self.hasZone2 else {
                completionBlock?(err)
                return
            }
            self.readZone2MuteState {
                completionBlock?(nil)
            }
        }
    }

    private func readMainMuteState(_ completionBlock: CommandNoResponseBlock) {
        guard !self.demoMode else {
            completionBlock?(nil)
            return
        }

        self.issueCommand("MU?", responseLineRegex: #"(MUON)|(MUOFF)"#, timeoutBlock: {
            completionBlock?(.tryAgain)
        }) { (str, err) in
            guard let _ = str else {
                completionBlock?(err ?? CommandError.noDataReturned)
                return
            }
            completionBlock?(nil)
        }
    }

    func toggleMuteState(isZone2: Bool, _ completionBlock: CommandNoResponseBlock = nil) {
        guard !self.demoMode else {
            self.lastMute = !(self.lastMute!)
            completionBlock?(nil)
            return
        }

        let muteBool = isZone2 ? self.zone2Mute : self.lastMute
        guard let muteState = muteBool else {
            self.readMuteState()
            completionBlock?(.tryAgain)
            return
        }
        var cmd = muteState ? "MUOFF" : "MUON"
        if isZone2 {
            cmd = "Z2\(cmd)"
        }
        self.issueCommand(cmd, responseLineRegex: "\(cmd).*", timeoutBlock: {
            completionBlock?(nil)
        }) { (str, error) in
            guard let _ = str else {
                completionBlock?(error ?? CommandError.noDataReturned)
                return
            }
            if isZone2 {
                self.zone2Mute = !muteState
            } else {
                self.lastMute = !muteState
            }
            completionBlock?(nil)
        }
    }

    /// Asks the receiver for a zone's volume. Gives what it answered, never a remembered value.
    func readVolume(isZone2: Bool, _ completionBlock: @escaping (Double?) -> Void) {
        guard !self.demoMode else {
            completionBlock(isZone2 ? self.zone2Volume : self.lastVolume)
            return
        }
        // Z2? answers with zone 2's power and source first
        self.issueCommand(isZone2 ? "Z2?" : "MV?", responseLineRegex: isZone2 ? "Z2[0-9]{2,3}" : #"MV(?!MAX).*"#, timeoutBlock: {
            completionBlock(nil)
        }) { [weak self] (str, _) in
            completionBlock(str.flatMap { self?.volumeFromString($0) })
        }
    }

    // VOLUME: "80" is 0dB
    func readVolume(_ completionBlock: CommandNoResponseBlock = nil) {
        guard !self.demoMode else {
            completionBlock?(nil)
            return
        }

        self.issueCommand("MV?", responseLineRegex: #"MV(?!MAX).*"#, timeoutBlock: {
            completionBlock?(.tryAgain)
        }) { (str, err) in
            guard let _ = str else {
                completionBlock?(err ?? CommandError.noDataReturned)
                return
            }
            completionBlock?(nil)
        }
    }

    func setVolume(volumeBetween0and1: Float, isZone2: Bool, _ completionBlock: CommandDoubleResponseBlock = nil) {
        // translate 0...1 to minimumVolume...maxAllowedSafeVolume
        let volume = (Double(volumeBetween0and1) * (maxAllowedSafeVolume - minimumVolume)) + minimumVolume
        self.setVolume(volume, isZone2: isZone2, completionBlock)
    }

    // Expects whole values from 0...volumeMax only!
    func setVolume(_ volumeDouble: Double, isZone2: Bool, _ completionBlock: CommandDoubleResponseBlock = nil) {
        guard (0...98).contains(volumeDouble) else {
            completionBlock?(nil, .invalidInput)
            return
        }

        guard !self.demoMode else {
            self.lastVolume = volumeDouble
            completionBlock?(volumeDouble, nil)
            return
        }

        let muteBool = isZone2 ? self.zone2Mute : self.lastMute
        if muteBool == true {
            // Maybe it was unmuted from the remote. Every step of a swipe ends up here, so one read at a time.
            if !self.isRereadingMuteState {
                self.isRereadingMuteState = true
                self.readMuteState { [weak self] _ in
                    self?.isRereadingMuteState = false
                }
            }
            completionBlock?(nil, .cannotChangeVolumeWhileMuted)
            return
        }

        let volumeBool = isZone2 ? self.zone2Volume : self.lastVolume
        if let lastVolume = volumeBool, lastVolume == volumeDouble {
            DLog("DC setVolume(\(volumeDouble)) - no change, doing a read instead")
            self.readVolume(isZone2: isZone2) { (volume) in
                completionBlock?(volume, volume == nil ? .tryAgain : nil)
            }
            return
        }

        let val: String
        if isZone2 || floor(volumeDouble) == volumeDouble {
            val = String(format: "%02d", Int(volumeDouble))
        } else {
            // we assume val is xx.5
            val = String(format: "%02d5", Int(volumeDouble))
        }

        // Volume changes don't queue up behind each other while swiping: a newer one replaces one not yet sent.
        self.issueCommand("\(isZone2 ? "Z2" : "MV")\(val)", coalesceKey: isZone2 ? "volume.z2" : "volume.main", responseLineRegex: isZone2 ? #"Z2(?!ON)[0-9]{2,3}.*"# : #"MV(?!MAX).*"#, timeoutBlock: {
            completionBlock?(nil, .tryAgain) // don't report old values here since changing so fast
        }) { (str, err) in
            DLog("DC setVolume(\(volumeDouble)): (\(val)) -> \(str ?? "nil") for zone \(isZone2 ? "2" : "1")")

            guard let str = str else {
                completionBlock?(nil, err ?? CommandError.noDataReturned)
                return
            }
            guard let dbl = self.volumeFromString(str) else {
                completionBlock?(nil, err ?? CommandError.dataReturnedNotUnderstood)
                return
            }
            if isZone2 {
                self.zone2Volume = dbl
            } else {
                self.lastVolume = dbl
            }
            completionBlock?(dbl, nil)
        }
    }

    /// Sends `command` and calls exactly one of `timeoutBlock` (no response in time) or `completionBlock`
    /// (a response, or an error), exactly once, on the main thread.
    ///
    /// - Parameters:
    ///   - coalesceKey: See `DenonConnection.send`.
    ///   - responseLineRegex: Matched at the start of a received line. nil accepts the next line received.
    func issueCommand(_ command: String, coalesceKey: String? = nil, responseLineRegex: String?, timeoutTime: TimeInterval? = nil, timeoutBlock: @escaping ()->Void, _ completionBlock: CommandStringResponseBlock) {
        guard !self.demoMode else {
            completionBlock?(responseLineRegex, nil)
            return
        }

        guard let connection = self.connection, self.isConnected else {
            // Make sure a connection is on its way, so trying again can work.
            if self.connection == nil {
                self.scheduleReconnect()
            }
            completionBlock?(nil, .noStream)
            return
        }

        if self.verbose { DLog("DC \(command.filter({ !$0.isWhitespace }))") }

        connection.send(command, matching: responseLineRegex, timeout: timeoutTime, coalesceKey: coalesceKey) { [weak self] result in
            switch result {
            case .response(let line):
                if self?.verbose == true { DLog("DC \(command.filter({ !$0.isWhitespace })) -> \(line)") }
                completionBlock?(line, nil)
            case .timedOut:
                DLog("DC issueCommand: \(command) TIMED OUT")
                timeoutBlock()
            case .failed(let error):
                if self?.verbose == true { DLog("DC issueCommand: \(command) failed - \(error)") }
                completionBlock?(nil, error)
            }
        }
    }

    private static let volumeRegex = try! NSRegularExpression(pattern: #"(?:Z2|MV)(?:MAX){0,1} ?([0-9]{2,3}).*"#, options: [])

    func volumeFromString(_ str: String) -> Double? {
        guard (str.hasPrefix("MV") || str.hasPrefix("Z2")), str.count >= 4 else {
            DLog("DC volumeFromString: warning, \(str) not MV/Z2xxx - not a volume")
            return nil
        }
        // Range: 00, 005 .... 10, 105, ... 98 (max)

        let nsrange = NSRange(str.startIndex..<str.endIndex, in: str)
        var dbl: Double?
        // the whole string itself is the first match range
        if let match = DenonController.volumeRegex.firstMatch(in: str, options: [], range: nsrange), match.numberOfRanges == 2, let firstCaptureRange = Range(match.range(at: 1), in: str) {
            let matchStr = String(str[firstCaptureRange])
            dbl = matchStr.count == 3 ? (Double(matchStr)! / 10.0) : Double(matchStr)
        }
        if self.verbose { DLog("DC volumeFromString: \(str) -> \(dbl ?? -999)") }

        return dbl
    }

    // handle side-effects of parsing output that wasn't asked for
    // NOT ON MAIN THREAD
    func parseResponseHelper(line: String) -> Bool {
        // new: handle power state changes
        if line.hasPrefix("PWSTANDBY") {
            DispatchQueue.main.async {
                self.lastPower = false
                self.zone2Power = false
                self.hvc?.powerStateDidUpdate()
            }
            return true
        }
        if line.hasPrefix("PWON") {
            // The system came out of standby, but maybe only zone 2 did. Ask which zones are on, after the second
            // the protocol asks for after a power on.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.readPowerAndZ2State { [weak self] (_, _) in
                    self?.hvc?.powerStateDidUpdate()
                }
            }
            return true
        }
        // Main zone switched on or off, from the remote for example. Also the answer to ZM?, the liveness probe,
        // so only tell the UI when it's an actual change.
        if line.hasPrefix("ZMON") || line.hasPrefix("ZMOFF") {
            let isOn = line.hasPrefix("ZMON")
            DispatchQueue.main.async {
                let changed = self.lastPower != nil && self.lastPower != isOn
                self.lastPower = isOn
                if changed {
                    self.hvc?.powerStateDidUpdate()
                }
            }
            return true
        }

        if line.hasPrefix("Z2") {
            DispatchQueue.main.async {
                self.hasZone2 = true
            }
            // Zone 2 things we handle here:
            // Z2ON, Z2OFF (power)
            // Z2NET (source)
            // Z201 (volume)
            // Z2MUON, Z2MUOFF (mute)

            if line.hasPrefix("Z2ON") {
                DispatchQueue.main.async {
                    self.zone2Power = true
                    self.hvc?.powerStateDidUpdate()
                }
                return true
            }
            if line.hasPrefix("Z2OFF") {
                DispatchQueue.main.async {
                    self.zone2Power = false
                    self.hvc?.powerStateDidUpdate()
                }
                return true
            }

            if let newSource = InputSourceSetting.init(str: line) {
                DispatchQueue.main.async {
                    self.zone2Source = newSource // has didSet
                }
                return true
            }

            // Note: Z2MU? returns "PVOFF" and then "Z2MUOFF" on my AVR-3600 when zone 2 is powered off
            if line.hasPrefix("Z2MUON") || line.hasPrefix("Z2MUOFF") {
                DispatchQueue.main.async {
                    if line.hasPrefix("Z2MUON") {
                        self.zone2Mute = true
                    } else if line.hasPrefix("Z2MUOFF") {
                        self.zone2Mute = false
                    } else {
                        assert(false)
                    }
                    self.hvc?.updateMuteState(muteState: self.zone2Mute, isZone2: true)
                }
                return true
            }

            // Z2 volume is expected to be in format Z201...Z298
            if let vol = self.volumeFromString(line) {
                DispatchQueue.main.async {
                    self.zone2Volume = vol
                    self.isZone2VolumeCurrent = true
                    self.hvc?.updateVolume(vol, isZone2: true)
                }
                return true
            }

            // unhandled Z2 command
            return false
        }
        if line.hasPrefix("MVMAX") {
            DispatchQueue.main.async {
                let maxVol = self.volumeFromString(line)
                if let maxVol = maxVol {
                    self.volumeMax = maxVol
                }
            }
            return true
        }
        if line.hasPrefix("SI") {
            DispatchQueue.main.async {
                if let newSource = InputSourceSetting.init(str: line) {
                    self.lastSource = newSource
                } else {
                    var source = InputSourceSetting.init(input: .unknown, isZone2: false)
                    let index = line.index(line.startIndex, offsetBy: 2)
                    source.code = line
                    source.displayLong = String(line.suffix(from: index))
                    source.displayShort = String(line.suffix(from: index).prefix(4))
                    self.lastSource = source // has didSet
                    DLog("DC readSourceState: unknown source \(line)")
                }
            }
            return true
        }
        if line.hasPrefix("MS") {
            DispatchQueue.main.async {
                let index = line.index(line.startIndex, offsetBy: 2)
                let surround = String(line.suffix(from: index))
                if surround.count > 0 {
                    self.lastSurroundMode = surround
                    self.hvc?.updateSurroundMode()
                }
            }
            return true
        }
        if line.hasPrefix("MV") && !line.hasPrefix("MVMAX") {
            DispatchQueue.main.async {
                let vol = self.volumeFromString(line)
                self.lastVolume = vol
                self.isMainVolumeCurrent = vol != nil
                self.hvc?.updateVolume(vol, isZone2: false)
            }
            return true
        }
        if line.hasPrefix("MU") {
            DispatchQueue.main.async {
                if line.hasPrefix("MUON") {
                    self.lastMute = true
                } else if line.hasPrefix("MUOFF") {
                    self.lastMute = false
                } else {
                    assert(false)
                }
                self.hvc?.updateMuteState(muteState: self.lastMute, isZone2: false)
            }
            return true
        }
        if line.hasPrefix("PSMULTEQ:"), let eq = MultiEQSetting.init(str: line) {
            DispatchQueue.main.async {
                self.lastEQ = eq
                self.hvc?.updateSurroundMode()
            }
            return true
        }

        return false
    }
}
