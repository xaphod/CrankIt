//
//  DenonTransport.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation
import Network

/// What a transport reports to its owner, always on the queue passed to `start(queue:)`.
enum DenonTransportEvent {
    /// The TCP connection is up.
    case ready
    /// Bytes arrived from the receiver.
    case received(Data)
    /// The receiver closed its end of the connection.
    case closedByPeer
    /// The connection could not be made, or broke.
    case failed(Error)
}

/// The byte pipe to a receiver. `DenonConnection` holds the protocol logic; a transport only moves bytes, so that
/// logic can be tested without a network.
protocol DenonTransport: AnyObject {
    /// Set before `start(queue:)`. After `cancel()` no more events are delivered.
    var eventHandler: ((DenonTransportEvent) -> Void)? { get set }
    func start(queue: DispatchQueue)
    /// `completion` runs on the transport's queue. An error means the connection is broken.
    func send(_ data: Data, completion: @escaping (Error?) -> Void)
    func cancel()
}

/// TCP via Network.framework.
final class NWConnectionTransport: DenonTransport {
    var eventHandler: ((DenonTransportEvent) -> Void)?
    private let connection: NWConnection
    private var isCancelled = false // only touched on the connection's queue

    init(host: String, port: UInt16, connectTimeout: TimeInterval) {
        let tcp = NWProtocolTCP.Options()
        // Commands are a few bytes and we wait for each answer: don't let Nagle's algorithm hold them back.
        tcp.noDelay = true
        tcp.connectionTimeout = max(1, Int(connectTimeout.rounded(.up)))
        // Lets the OS notice a receiver that vanished (standby with network off, Wi-Fi gone) while we were idle,
        // instead of us finding out on the next swipe.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcp)
        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 23)
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
    }

    func start(queue: DispatchQueue) {
        // Weak: a strong reference here would keep a forgotten connection, and the receiver's one telnet slot, alive.
        self.connection.stateUpdateHandler = { [weak self] state in
            self?.stateChanged(state)
        }
        self.connection.start(queue: queue)
    }

    private func stateChanged(_ state: NWConnection.State) {
        guard !self.isCancelled else { return }
        switch state {
        case .ready:
            self.eventHandler?(.ready)
            self.receive()
        case .waiting(let error), .failed(let error):
            // `.waiting` only retries when the network path changes, so a refused or timed out connection would
            // wait there forever. Report it, and let the owner retry on its own schedule.
            self.eventHandler?(.failed(error))
        default:
            break
        }
    }

    private func receive() {
        self.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, !self.isCancelled else { return }
            if let data = data, !data.isEmpty {
                self.eventHandler?(.received(data))
                guard !self.isCancelled else { return }
            }
            if let error = error {
                self.eventHandler?(.failed(error))
                return
            }
            if isComplete {
                // The receiver hung up. NWConnection stays `.ready` after this, so this is our only signal.
                self.eventHandler?(.closedByPeer)
                return
            }
            self.receive()
        }
    }

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        self.connection.send(content: data, completion: .contentProcessed { error in
            completion(error)
        })
    }

    func cancel() {
        self.isCancelled = true
        self.eventHandler = nil
        self.connection.stateUpdateHandler = nil
        self.connection.cancel()
    }
}
