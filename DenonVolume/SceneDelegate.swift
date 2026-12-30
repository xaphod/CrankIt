//
//  SceneDelegate.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit
import StoreKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    // Created by UIKit from Main.storyboard (UISceneStoryboardFile in Info.plist).
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if AppDelegate.isRunningUnitTests {
            // The unit tests run inside the app: don't start discovery or the review prompt under them.
            self.window?.rootViewController = UIViewController()
            return
        }

        AppDelegate.shared.svs.start()

        let opens = UserDefaults.standard.integer(forKey: "appDelegate.appOpens") + 1
        UserDefaults.standard.set(opens, forKey: "appDelegate.appOpens")
        if opens == 15, let windowScene = scene as? UIWindowScene {
            SKStoreReviewController.requestReview(in: windowScene)
        }
    }
}
