//
//  InputSourceTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

final class InputSourceTests: XCTestCase {
    private let spotifyHiddenKey = "spotify.inputSourceHidden"
    private var savedValue: Any?

    override func setUp() {
        super.setUp()
        self.savedValue = UserDefaults.standard.object(forKey: self.spotifyHiddenKey)
        UserDefaults.standard.removeObject(forKey: self.spotifyHiddenKey)
    }

    override func tearDown() {
        UserDefaults.standard.set(self.savedValue, forKey: self.spotifyHiddenKey)
        super.tearDown()
    }

    func testSpotifyStartsHiddenAndCanBeShown() {
        XCTAssertTrue(InputSourceSetting(input: .spotify, isZone2: false).isHidden)

        var spotify = InputSourceSetting(input: .spotify, isZone2: false)
        spotify.isHidden = false // "Show Spotify"

        // The sources menu creates its settings afresh each time it opens.
        XCTAssertFalse(InputSourceSetting(input: .spotify, isZone2: false).isHidden, "every new Spotify setting used to hide it again")
        XCTAssertFalse(InputSourceSetting(input: .spotify, isZone2: true).isHidden)
    }

    func testOtherSourcesStartShown() {
        XCTAssertFalse(InputSourceSetting(input: .tv, isZone2: false).isHidden)
    }
}
