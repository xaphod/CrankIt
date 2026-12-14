//
//  DenonReceiver.swift
//  DenonVolume
//
//  Created by Tim Carr on 5/4/20.
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation
import XMLCoder

// Used by discovery. Note that the parser does NOT expect the top-level <root> to be included here
struct Receiver : Codable {
    /// Reads the UPnP device description that discovery fetches from each device.
    static func fromDeviceDescription(_ xml: Data) throws -> Receiver {
        let decoder = XMLDecoder.init()
        decoder.shouldProcessNamespaces = true
        return try decoder.decode(Receiver.self, from: xml)
    }

    var worksWithCrankIt: Bool {
        self.device.manufacturer.caseInsensitiveCompare("Denon") == .orderedSame
        || self.device.manufacturer.caseInsensitiveCompare("Marantz") == .orderedSame
    }
    var description: String { "\(self.device.friendlyName ?? self.device.manufacturer) - \(self.device.modelNumber ?? self.device.modelName ?? self.device.modelDescription ?? self.ipAddress ?? "n/a")" }
    var ipAddress: String?
    
    struct Device: Codable {
        let friendlyName: String? // Living Room
        let manufacturer: String // Denon
        let modelDescription: String? // AV SURROUND RECEIVER
        let modelName: String? // *AVR-X3300W
        let modelNumber: String? // X3300W
    }
    let device: Device
}

extension Array where Element == Receiver {
    /// Adds `receiver` unless the list already has one at its address. A receiver advertises several UPnP
    /// devices that all say Denon or Marantz, so discovery can find the same one more than once.
    mutating func addIfNew(_ receiver: Receiver) {
        guard !self.contains(where: { $0.ipAddress == receiver.ipAddress }) else { return }
        self.append(receiver)
    }
}
