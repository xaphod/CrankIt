//
//  AppDelegate.swift
//  DenonVolume
//
//  Created by Tim Carr on 4/29/20.
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit
import FirebaseCore

let buildNumberString = Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as! String
var buildNumber: Int? {
    if let build = Int(buildNumberString) { return build }
    return nil
}
let versionString = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
let versionBuildString = "\(versionString ?? "")"

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var denon: DenonController?
    let svs = SVSController()
    var zone = 1 // which zone the UI is showing, and is being controlled by physical vol buttons

    // The window and its life cycle belong to SceneDelegate: the iOS 27 SDK requires the scene life cycle.
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        if AppDelegate.isRunningUnitTests {
            return true // the unit tests run inside the app: no Firebase or review prompt under them
        }

        FirebaseApp.configure()
        return true
    }
}

extension AppDelegate {
    static let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static var shared: AppDelegate {
        return UIApplication.shared.delegate as! AppDelegate
    }
}
