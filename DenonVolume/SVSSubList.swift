//
//  SVSSubList.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation

struct SVSSub: Equatable {
    let id: UUID
    var name: String
}

/// The SVS subs in range. Subs don't say goodbye, so one that hasn't been seen for a while is dropped.
struct SVSSubList {
    static let lifetime = 25.0 // a few searches

    private(set) var subs = [SVSSub]()
    private var lastSeen = [UUID: Date]()

    mutating func seen(id: UUID, name: String?, at date: Date = Date()) {
        self.lastSeen[id] = date
        if let index = self.subs.firstIndex(where: { $0.id == id }) {
            if let name = name { self.subs[index].name = name }
        } else {
            self.subs.append(SVSSub(id: id, name: name ?? "SVS subwoofer"))
        }
    }

    mutating func remove(_ id: UUID) {
        self.subs.removeAll { $0.id == id }
        self.lastSeen[id] = nil
    }

    mutating func removeExpired(at date: Date = Date()) {
        self.subs.map { $0.id }.filter { date.timeIntervalSince(self.lastSeen[$0] ?? .distantPast) > SVSSubList.lifetime }.forEach {
            self.remove($0)
        }
    }

    /// The sub's name, with something to tell it apart from another one of the same name.
    func title(for sub: SVSSub) -> String {
        guard self.subs.filter({ $0.name == sub.name }).count > 1 else { return sub.name }
        return "\(sub.name) (\(sub.id.uuidString.suffix(4)))"
    }
}
