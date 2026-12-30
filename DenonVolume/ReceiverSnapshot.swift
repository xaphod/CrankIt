//
//  ReceiverSnapshot.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation

/// What the screen showed last, so the next launch has something to show while it connects. Only ever for display:
/// it may be long out of date, so no volume to set may be worked out from it.
struct ReceiverSnapshot: Codable, Equatable {
    struct NowPlaying: Codable, Equatable {
        var song: String
        var artist: String
        var artURL: URL?
    }

    var host: String
    var volume: Double
    var isMuted: Bool
    var volumeMax: Double
    var source: String?
    var surroundMode: String?
    var zone2Volume: Double?
    var isZone2Active = false // on, and not muted
    var nowPlaying: NowPlaying?

    private static let key = "receiverSnapshot.v1"

    static func load(host: String, from defaults: UserDefaults = .standard) -> ReceiverSnapshot? {
        guard let data = defaults.data(forKey: self.key), let snapshot = try? JSONDecoder().decode(ReceiverSnapshot.self, from: data), snapshot.host == host else {
            return nil
        }
        return snapshot
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: ReceiverSnapshot.key)
    }
}
