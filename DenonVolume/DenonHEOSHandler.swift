//
//  DenonHEOSHandler.swift
//  DenonVolume
//
//  Created by Tim Carr on 2024-12-01.
//  Copyright © 2024 Solodigitalis. All rights reserved.
//

import UIKit

/// HEOS (port 1255): now playing and the transport controls, for the receiver's own HEOS player.
///
/// Threading: lines arrive on the connection's queue and are only decoded there; everything else, all state
/// included, happens on the main thread.
class DenonHEOSHandler {
    enum PlayState : String {
        case pause
        case play
        case stop
    }
    var playState = PlayState.pause {
        didSet {
            guard self.playState != oldValue, let report = self.progressReport else { return }
            // Carry on, or stay, where the song was when this changed.
            self.progressReport = report.moved(to: Date(), isPlaying: oldValue == .play)
            self.dc?.hvc?.songProgressChanged()
        }
    }

    /// How far through the song we are, from 0 to 1. Nil when unknown, or when there's no end to get to (a radio
    /// station, an input). HEOS can only report this: it has no command to seek.
    var progress: Float? { return self.progressReport?.fraction }
    /// The same, allowing for the time since HEOS reported it: that can be 5 seconds.
    func progress(at date: Date) -> Float? {
        return self.progressReport?.moved(to: date, isPlaying: self.playState == .play).fraction
    }
    private var progressReport: SongProgress? {
        didSet {
            if (self.progressReport == nil) != (oldValue == nil) || self.progressReport?.position != oldValue?.position {
                self.dc?.hvc?.songProgressChanged()
            }
        }
    }

    weak var dc: DenonController? // it owns us
    private(set) var pid: Int?
    /// Wait between get_players attempts while the receiver's HEOS module is starting up.
    var retryDelay: TimeInterval = 2
    static let maxGetPlayersAttempts = 5
    private var getPlayersAttempt = 0
    private var getPlayersRetry: DispatchWorkItem?
    /// The connection whose state we've read and that we've registered for change events on.
    private weak var initializedConnection: DenonConnection?
    private let decoder = JSONDecoder.init()

    init(dc: DenonController) {
        self.dc = dc
    }

    func heosConnected(connection: DenonConnection) {
        DLog("heosConnected()")
        self.getPlayersRetry?.cancel()
        self.getPlayersRetry = nil
        self.getPlayersAttempt = 0
        self.getPlayers(connection: connection)
    }

    /// The answer is handled in handle(_:): it also comes after a players_changed event.
    func getPlayers(connection: DenonConnection) {
        connection.send("heos://player/get_players", matching: DenonHEOSHandler.responsePattern("player/get_players")) { [weak self, weak connection] result in
            guard let self = self, let connection = connection, case .timedOut = result else { return }
            DLog("HEOSHandler getPlayers() timed out")
            self.retryGetPlayers(connection: connection)
        }
    }

    /// Right after the first connection the HEOS module can't answer player commands yet: it's still finding the
    /// players (spec 2.1.1). So try again for a while.
    private func retryGetPlayers(connection: DenonConnection) {
        guard self.getPlayersRetry == nil else { return }
        guard self.getPlayersAttempt + 1 < DenonHEOSHandler.maxGetPlayersAttempts else {
            DLog("HEOSHandler: no HEOS player after \(DenonHEOSHandler.maxGetPlayersAttempts) attempts, giving up")
            return
        }
        self.getPlayersAttempt += 1
        let work = DispatchWorkItem { [weak self, weak connection] in
            guard let self = self else { return }
            self.getPlayersRetry = nil
            guard let connection = connection, connection === self.dc?.heosConnection else { return }
            self.getPlayers(connection: connection)
        }
        self.getPlayersRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + self.retryDelay, execute: work)
    }

    /// get_players lists every player in the HEOS system: other HEOS speakers too, and the receiver isn't
    /// necessarily first. Pick it by address, then by name.
    private func receiversPlayer(among players: [HEOSPlayer]) -> HEOSPlayer? {
        if let host = self.dc?.host, let player = players.first(where: { $0.ip == host }) {
            return player
        }
        if let name = self.dc?.receiver.device.friendlyName, let player = players.first(where: { $0.name == name }) {
            return player
        }
        if players.count > 1 {
            DLog("HEOSHandler: WARNING, can't tell which of \(players.count) HEOS players is this receiver, using the first")
        }
        return players.first
    }

    private func playerFound(_ pid: Int, connection: DenonConnection) {
        self.getPlayersRetry?.cancel()
        self.getPlayersRetry = nil
        let changed = pid != self.pid
        self.pid = pid
        guard changed || self.initializedConnection !== connection else { return }
        DLog("HEOSHandler: pid=\(pid)")
        self.initializedConnection = connection
        self.progressReport = nil // the song may have changed since
        // Spec 2.1.1: read the current state, then register for change events. The answers arrive as events.
        self.getNowPlayingMedia(connection: connection)
        connection.send("heos://player/get_play_state?pid=\(pid)", matching: nil, expectsResponse: false)
        connection.send("heos://system/register_for_change_events?enable=on", matching: nil, expectsResponse: false)
    }

    func getNowPlayingMedia(connection: DenonConnection) {
        guard let pid = self.pid else { return }
        connection.send("heos://player/get_now_playing_media?pid=\(pid)", matching: nil, expectsResponse: false)
    }

    func playPrevious(connection: DenonConnection) {
        guard let pid = self.pid else { return }
        connection.send("heos://player/play_previous?pid=\(pid)", matching: DenonHEOSHandler.responsePattern("player/play_previous"))
    }

    func playNext(connection: DenonConnection) {
        guard let pid = self.pid else { return }
        connection.send("heos://player/play_next?pid=\(pid)", matching: DenonHEOSHandler.responsePattern("player/play_next"))
    }

    func setPlay(connection: DenonConnection) {
        self.setPlayState(.play, connection: connection)
    }

    /// Radio stations from some services (TuneIn, iHeartRadio, SiriusXM) can't pause, only stop (spec 2.1.3).
    func setPause(connection: DenonConnection) {
        self.setPlayState(.pause, connection: connection) { [weak self, weak connection] succeeded in
            guard !succeeded, let self = self, let connection = connection else { return }
            DLog("HEOSHandler: pause refused, stopping instead")
            self.setPlayState(.stop, connection: connection)
        }
    }

    /// The answer, like the player_state_changed event, updates playState (see handle(_:)). `completion` gets
    /// whether the receiver accepted it; it isn't called when there was no answer.
    private func setPlayState(_ state: PlayState, connection: DenonConnection, completion: ((Bool) -> Void)? = nil) {
        guard let pid = self.pid else { return }
        connection.send("heos://player/set_play_state?pid=\(pid)&state=\(state.rawValue)", matching: DenonHEOSHandler.responsePattern("player/set_play_state")) { result in
            guard case .response(let line) = result, let data = line.data(using: .utf8), let root = try? JSONDecoder.init().decode(HEOSRoot.self, from: data) else {
                return
            }
            completion?(root.heos.isSuccess)
        }
    }

    // NOT ON MAIN THREAD: runs on the connection's queue
    func parseResponseHelper(line: String, connection: DenonConnection) -> Bool {
        guard let data = line.data(using: .utf8), let root = try? JSONDecoder.init().decode(HEOSRoot.self, from: data) else {
            DLog("DenonHEOSHandler: WARNING, could not decode: \(line)")
            return false
        }
        DispatchQueue.main.async { [weak self, weak connection] in
            guard let self = self, let connection = connection else { return }
            self.handle(root.heos, data: data, connection: connection)
        }
        return true
    }

    private func handle(_ heos: HEOSCommand, data: Data, connection: DenonConnection) {
        guard connection === self.dc?.heosConnection else { return } // from a connection since replaced
        let parts = heos.messageParts
        let isAboutOurPlayer = self.pid != nil && parts["pid"] == self.pid.map { String($0) }

        switch heos.name {
        case "player/get_players":
            guard !heos.isUnderProcess else { return } // the real answer follows
            guard heos.isSuccess, let players = (try? self.decoder.decode(PayloadArrayResponse<HEOSPlayer>.self, from: data))?.payload, let player = self.receiversPlayer(among: players) else {
                DLog("HEOSHandler get_players: no player yet (\(heos.message ?? ""))")
                self.retryGetPlayers(connection: connection)
                return
            }
            self.playerFound(player.pid, connection: connection)

        case "event/players_changed":
            self.getPlayers(connection: connection) // our pid may have changed

        case "player/get_now_playing_media":
            guard heos.isSuccess, isAboutOurPlayer, let nowPlaying = (try? self.decoder.decode(PayloadSingleResponse<NowPlayingMedia>.self, from: data))?.payload else {
                return
            }
            // HEOS sends every field, empty when it has nothing: "" counts as missing.
            func value(_ text: String?) -> String? {
                guard let text = text, !text.isEmpty else { return nil }
                return HEOSCommand.decode(text)
            }
            let song = value(nowPlaying.song)
            let station = value(nowPlaying.station)
            // No artist (a station, an input): show the station there, unless it's already standing in for the song.
            let artist = value(nowPlaying.artist) ?? (song != nil ? station : nil)
            var userInfo: [AnyHashable : Any] = [
                NowPlayingMediaNotificationKeys.song: song ?? station ?? "",
                NowPlayingMediaNotificationKeys.artist: artist ?? "",
            ]
            if let url = DenonHEOSHandler.albumArtURL(nowPlaying.image_url) {
                userInfo[NowPlayingMediaNotificationKeys.mediaUrl] = url
            }
            if let album = value(nowPlaying.album) {
                userInfo[NowPlayingMediaNotificationKeys.album] = album
            }
            NotificationCenter.default.post(name: .nowPlayingChanged, object: nil, userInfo: userInfo)

        case "event/player_now_playing_changed":
            if isAboutOurPlayer {
                self.progressReport = nil // of the previous song
                self.getNowPlayingMedia(connection: connection)
            }

        case "event/player_now_playing_progress": // every few seconds while playing
            guard isAboutOurPlayer else { return }
            self.progressReport = SongProgress(position: parts["cur_pos"], duration: parts["duration"], date: Date())

        case "event/player_state_changed", "player/get_play_state", "player/set_play_state":
            /*
             ("{\"heos\": {\"command\": \"event/player_state_changed\", \"message\": \"pid=-1320513458&state=pause\"}}\r\n")
             */
            // Other HEOS speakers in the house report here too.
            guard heos.isSuccess, isAboutOurPlayer, let state = parts["state"], let playState = PlayState.init(rawValue: state) else {
                return
            }
            self.playState = playState
            self.dc?.hvc?.updatePlayPauseButton(playState: playState) // so stop=pause

        default:
            DLog("DenonHEOSHandler: \(heos.name) is not yet handled")
        }
    }

    /// The art to load for `imageURL`. Like all HEOS text it arrives with '&', '=' and '%' encoded. And ATS only
    /// lets plain http through on the local network (a DLNA server), so art from the internet is asked for
    /// over https: as http it couldn't load at all.
    static func albumArtURL(_ imageURL: String?) -> URL? {
        guard let imageURL = imageURL, !imageURL.isEmpty, var components = URLComponents(string: HEOSCommand.decode(imageURL)) else {
            return nil
        }
        if components.scheme?.lowercased() == "http", let host = components.host, !DenonHEOSHandler.isOnLocalNetwork(host) {
            components.scheme = "https"
        }
        return components.url
    }

    private static func isOnLocalNetwork(_ host: String) -> Bool {
        if host.hasSuffix(".local") || !host.contains(".") {
            return true // mDNS names, bare names, IPv6
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else {
            return false // a domain name
        }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31):
            return true
        default:
            return false
        }
    }

    /// Matches the answer to `command`, but not the "command under process" notice that can come first.
    static func responsePattern(_ command: String) -> String {
        return #"(?!.*command under process).*"command": *" *"# + NSRegularExpression.escapedPattern(for: command) + #" *""#
    }
}

/// Where a song was at some moment.
struct SongProgress {
    private(set) var position: TimeInterval
    let duration: TimeInterval
    private(set) var date: Date

    /// As HEOS reports them: both in milliseconds, and a duration of 0 for what has no end.
    init?(position: String?, duration: String?, date: Date) {
        guard let position = position.flatMap(Double.init), let duration = duration.flatMap(Double.init), duration > 0 else {
            return nil
        }
        self.position = position / 1000
        self.duration = duration / 1000
        self.date = date
    }

    var fraction: Float {
        return Float(min(max(self.position / self.duration, 0), 1))
    }

    func moved(to date: Date, isPlaying: Bool) -> SongProgress {
        var moved = self
        if isPlaying {
            moved.position += max(0, date.timeIntervalSince(self.date))
        }
        moved.date = date
        return moved
    }
}

extension Notification.Name {
    static let nowPlayingChanged = Notification.Name.init(rawValue: "now-playing-changed")
}
