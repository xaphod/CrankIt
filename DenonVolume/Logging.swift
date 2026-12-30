//
//  Logging.swift
//  DenonVolume
//
//  Created by Tim Carr on 5/1/20.
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit

let timeSeparator = " - "

/// Debug builds only. In release builds the message isn't even built, so logging on hot paths (every volume step)
/// costs nothing.
func DLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    Logging.LLog(Logging.timestampFormatter.string(from: Date()) + timeSeparator + message())
    #endif
}

class Logging {
    weak static var debugLabel: UILabel?
    static var debugLabelAll = true
    private static var lineMinus3: String?
    private static var lineMinus2: String?
    private static var lineMinus1: String?

    // DateFormatter is expensive to create; formatting with a shared one is thread safe.
    fileprivate static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter.init()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS"
        return formatter
    }()

    static func LLog(_ format: String) {
        #if DEBUG
        NSLog("%@", format) // never pass logged text as the format: a "%" in a received line would be read as a specifier
        DispatchQueue.main.async {
            if debugLabelAll {
                debugLabel?.text = (debugLabel?.text ?? "") + "\n" + format
                return
            }
            debugLabel?.text = "\(Logging.lineMinus3 ?? "")\n\(Logging.lineMinus2 ?? "")\n\(Logging.lineMinus1 ?? "")\n\(format)"
            Logging.lineMinus3 = Logging.lineMinus2
            Logging.lineMinus2 = Logging.lineMinus1
            Logging.lineMinus1 = format
        }
        #endif
    }
}
