//
//  SVSProtocol.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import Foundation

/// The frames SVS subwoofers exchange over Bluetooth LE. SVS doesn't document them; the format was worked out by
/// pySVS (https://github.com/logon84/pySVS, MIT license, © Rubén López).
///
/// A frame, all numbers little-endian:
///
///     AA | type (2) | length of the whole frame (2) | body | CRC-16/XMODEM of everything before it (2)
///
/// The body of a read or write is a memory ID (4), an offset (2), a size (2) and, for a write, the data. A read's
/// reply has 4 more bytes in front of those, and the data (then possibly padding) after them.
enum SVSProtocol {
    static let volumeRange = -60.0...0.0 // dB

    private static let preamble: UInt8 = 0xAA
    private static let headerLength = 5
    private static let crcLength = 2
    private static let maxFrameLength = 512 // the longest real one is under 100

    private static let writeType: [UInt8] = [0xF0, 0x1F]
    private static let readType: [UInt8] = [0xF1, 0x1F]
    private static let readReplyType: [UInt8] = [0xF2, 0x00]

    private static let settingsID = 4
    private static let settingsSize = 52
    private static let volumeOffset = 0x2C
    private static let volumeSize = 2

    // MARK: Sending

    static let readVolume = frame(type: readType, body: address(offset: volumeOffset, size: volumeSize))

    /// Reads every setting, the volume among them.
    static let readAllSettings = frame(type: readType, body: address(offset: 0, size: settingsSize))

    /// Volumes outside `volumeRange` are clamped to it.
    static func writeVolume(_ volume: Double) -> Data {
        let clamped = min(max(volume, self.volumeRange.lowerBound), self.volumeRange.upperBound)
        let tenths = UInt16(bitPattern: Int16((clamped * 10).rounded()))
        return self.frame(type: self.writeType, body: self.address(offset: self.volumeOffset, size: self.volumeSize) + self.bytes(tenths))
    }

    private static func address(offset: Int, size: Int) -> [UInt8] {
        return self.bytes(UInt16(self.settingsID)) + [0, 0] + self.bytes(UInt16(offset)) + self.bytes(UInt16(size))
    }

    static func frame(type: [UInt8], body: [UInt8]) -> Data {
        let length = self.headerLength + body.count + self.crcLength
        let content = [self.preamble] + type + self.bytes(UInt16(length)) + body
        return Data(content + self.bytes(self.crc(content)))
    }

    // MARK: Receiving

    /// The volume in a complete frame, or nil if the frame doesn't hold a believable one.
    static func volume(in frame: [UInt8]) -> Double? {
        guard frame.count >= self.headerLength + self.crcLength, Array(frame[1...2]) == self.readReplyType else { return nil }
        let body = Array(frame[self.headerLength..<(frame.count - self.crcLength)].dropFirst(4))
        guard body.count >= 8, self.number(body, at: 0) == self.settingsID, self.number(body, at: 2) == 0 else { return nil }
        let offset = self.number(body, at: 4)
        let size = self.number(body, at: 6)
        let index = 8 + self.volumeOffset - offset
        guard
            offset <= self.volumeOffset,
            offset + size >= self.volumeOffset + self.volumeSize,
            index + self.volumeSize <= body.count
        else { return nil }
        let volume = Double(Int16(bitPattern: UInt16(self.number(body, at: index)))) / 10
        return self.volumeRange.contains(volume) ? volume : nil
    }

    /// Cuts the notification stream into frames. The sub sends frames back to back in 20-byte pieces, so frames and
    /// notifications don't line up.
    struct FrameAssembler {
        private var buffer = [UInt8]()

        /// Returns every valid frame the new data completes.
        mutating func add(_ data: Data) -> [[UInt8]] {
            self.buffer += data
            var frames = [[UInt8]]()
            while let start = self.buffer.firstIndex(of: SVSProtocol.preamble) {
                self.buffer.removeFirst(start)
                guard self.buffer.count >= SVSProtocol.headerLength else { return frames }
                let length = SVSProtocol.number(self.buffer, at: 3)
                guard (SVSProtocol.headerLength + SVSProtocol.crcLength...SVSProtocol.maxFrameLength).contains(length) else {
                    self.buffer.removeFirst() // not a real frame start
                    continue
                }
                guard self.buffer.count >= length else { return frames }
                let content = Array(self.buffer[..<(length - SVSProtocol.crcLength)])
                guard SVSProtocol.number(self.buffer, at: length - SVSProtocol.crcLength) == Int(SVSProtocol.crc(content)) else {
                    self.buffer.removeFirst()
                    continue
                }
                frames.append(Array(self.buffer[..<length]))
                self.buffer.removeFirst(length)
            }
            self.buffer = []
            return frames
        }
    }

    // MARK: Bytes

    private static func bytes(_ value: UInt16) -> [UInt8] {
        return [UInt8(value & 0xFF), UInt8(value >> 8)]
    }

    private static func number(_ bytes: [UInt8], at index: Int) -> Int {
        return Int(bytes[index]) | Int(bytes[index + 1]) << 8
    }

    /// CRC-16/XMODEM: polynomial 0x1021, starting from 0.
    private static func crc(_ bytes: [UInt8]) -> UInt16 {
        return bytes.reduce(UInt16(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte) << 8) { crc, _ in
                crc & 0x8000 != 0 ? crc << 1 ^ 0x1021 : crc << 1
            }
        }
    }
}
