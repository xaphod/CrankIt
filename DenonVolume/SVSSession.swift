//
//  SVSSession.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation

/// The conversation with one connected SVS sub: reads its volume, writes new ones no faster than it can take them,
/// and reads back what it ended up with. Knows nothing about Bluetooth. Main thread only.
class SVSSession {
    struct Timing {
        var replyTimeout = 1.5
        /// The least time between two commands. The sub drops commands that come faster.
        var commandGap = 0.2
        /// How long after the last write to read the volume back.
        var settleDelay = 0.5
        var maxReads = 3
    }

    /// The sub reported its volume.
    var onVolume: ((Double) -> Void)?
    /// The sub stopped answering, or never did.
    var onUnresponsive: (() -> Void)?

    private let timing: Timing
    private let send: (Data) -> Void
    private var assembler = SVSProtocol.FrameAssembler()
    private var pendingVolume: Double?
    /// True from setVolume() until the volume is read back: what the sub reports meanwhile may already be outdated.
    private var isWriting = false
    private var lastSent: DispatchTime?
    private var timer: DispatchWorkItem?

    init(timing: Timing = .init(), send: @escaping (Data) -> Void) {
        self.timing = timing
        self.send = send
    }

    deinit {
        self.timer?.cancel()
    }

    func start() {
        self.readVolume(attempt: 1)
    }

    /// While a volume waits for its turn, a newer one replaces it.
    func setVolume(_ volume: Double) {
        self.pendingVolume = volume
        self.isWriting = true
        self.writePendingVolume()
    }

    func receive(_ data: Data) {
        for frame in self.assembler.add(data) {
            guard let volume = SVSProtocol.volume(in: frame), !self.isWriting else { continue }
            self.timer?.cancel()
            self.onVolume?(volume)
        }
    }

    private func writePendingVolume() {
        guard let volume = self.pendingVolume else { return }
        if let lastSent = self.lastSent {
            let next = lastSent + self.timing.commandGap
            if next > .now() {
                self.schedule(at: next) { $0.writePendingVolume() }
                return
            }
        }
        self.pendingVolume = nil
        self.sendNow(SVSProtocol.writeVolume(volume))
        self.schedule(at: .now() + self.timing.settleDelay) { $0.readVolume(attempt: 1) }
    }

    private func readVolume(attempt: Int) {
        self.isWriting = false
        guard attempt <= self.timing.maxReads else {
            self.onUnresponsive?()
            return
        }
        if attempt > 1 {
            self.assembler = .init() // in case half a frame is what's in the way
        }
        // The alternative is the read the SVS app and others use on connecting, should a model insist on it.
        self.sendNow(attempt % 2 == 1 ? SVSProtocol.readVolume : SVSProtocol.readAllSettings)
        self.schedule(at: .now() + self.timing.replyTimeout) { $0.readVolume(attempt: attempt + 1) }
    }

    private func sendNow(_ data: Data) {
        self.lastSent = .now()
        self.send(data)
    }

    /// There is only ever one next step: scheduling one replaces the one before.
    private func schedule(at time: DispatchTime, _ step: @escaping (SVSSession) -> Void) {
        self.timer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            step(self)
        }
        self.timer = work
        DispatchQueue.main.asyncAfter(deadline: time, execute: work)
    }
}
