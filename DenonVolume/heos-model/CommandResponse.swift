//
//  CommandResponse.swift
//  DenonVolume
//
//  Created by Tim Carr on 2024-12-01.
//  Copyright © 2024 Solodigitalis. All rights reserved.
//

import Foundation

// the value after "heos".

// Example: we sent a get_players command
// "{\"heos\": {\"command\": \"player/get_players\", \"result\": \"success\", \"message\": \"\"}, \"payload\": [{\"name\": \"Denon AVR-X3600H\", \"pid\": -1320513458, \"model\": \"Denon AVR-X3600H\", \"version\": \"3.34.410\", \"ip\": \"192.168.1.218\", \"network\": \"wifi\", \"lineout\": 0, \"serial\": \"BHA36190806276\"}]}\r\n"

// Example: someone (not us) changed the volume
// {"heos": {"command": "event/player_volume_changed", "message": "pid=-1320513458&level=40&mute=off"}}

struct HEOSRoot : Codable {
    var heos: HEOSCommand
}

struct HEOSCommand : Codable {
    var command: String // what
    /// Absent from some events (players_changed, sources_changed, groups_changed).
    var message: String?
    /// Absent from events. "fail" carries eid=...&text=... in the message.
    var result: String?

    /// The spec's examples pad some names with spaces (" event/player_now_playing_changed").
    var name: String {
        return self.command.trimmingCharacters(in: .whitespaces)
    }

    var isSuccess: Bool {
        return self.result?.trimmingCharacters(in: .whitespaces) != "fail"
    }

    /// Sent first when an answer takes a while; the real one follows.
    var isUnderProcess: Bool {
        return self.message?.contains("command under process") == true
    }

    /// "pid=1&state=play" as [pid: 1, state: play]. Parts without "=" are skipped.
    var messageParts: [String: String] {
        var parts = [String: String]()
        for part in (self.message ?? "").split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            parts[String(pair[0])] = HEOSCommand.decode(String(pair[1]))
        }
        return parts
    }

    /// HEOS encodes '&', '=' and '%' in the text it sends as %26, %3D and %25.
    static func decode(_ text: String) -> String {
        return text
            .replacingOccurrences(of: "%26", with: "&")
            .replacingOccurrences(of: "%3D", with: "=", options: .caseInsensitive)
            .replacingOccurrences(of: "%25", with: "%") // last, so "%2526" becomes "%26" and not "&"
    }
}

enum HEOSCommandResponseResult : String, Codable {
    case success
    case fail
}

struct HEOSCommandResponse : Codable {
    var command: String // what
    var message: String
    var result: HEOSCommandResponseResult
}
