//
//  VolumeDrag.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation

/// One swipe on a volume bar. What it shows follows the finger from the start, but nothing is sent until the
/// receiver has said what its volume really is: a swipe that starts from an outdated value could make it a lot louder.
final class VolumeDrag {
    let isZone2: Bool
    private let limit: Double
    private let shownStart: Double?
    private var confirmedStart: Double?
    private var isConfirming = true
    private var lastSent: Double?
    private var unanswered = 0

    /// How far the finger has moved, as a change in volume.
    var offset = 0.0
    var hasEnded = false

    /// - Parameters:
    ///   - shownStart: the last known volume, if any
    ///   - limit: the highest volume to ask for
    init(isZone2: Bool, shownStart: Double?, limit: Double) {
        self.isZone2 = isZone2
        self.shownStart = shownStart
        self.limit = limit
    }

    /// The volume under the finger.
    var volume: Double? {
        return (self.confirmedStart ?? self.shownStart).map(self.target)
    }

    /// nil: the receiver didn't answer. Then this swipe does nothing.
    func confirm(start: Double?) {
        self.isConfirming = false
        self.confirmedStart = start
    }

    /// The volume to set now, if it's another one than before. Call `answered()` once that's done.
    func nextToSend() -> Double? {
        guard let start = self.confirmedStart, self.offset != 0 || self.lastSent != nil else { return nil }
        let target = self.target(from: start)
        guard target != self.lastSent else { return nil }
        self.lastSent = target
        self.unanswered += 1
        return target
    }

    func answered() {
        self.unanswered -= 1
    }

    /// The finger is up and the receiver has had its say: show what it reports again.
    var isFinished: Bool {
        return self.hasEnded && !self.isConfirming && self.unanswered == 0
    }

    private func target(from start: Double) -> Double {
        let volume = max(min(start + self.offset, self.limit), 0)
        return volume.round(nearest: self.isZone2 ? 1 : 0.5) // zone 2 cannot do half dBs like 33.5
    }
}
