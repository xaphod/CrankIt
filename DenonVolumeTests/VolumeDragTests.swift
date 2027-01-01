//
//  VolumeDragTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

final class VolumeDragTests: XCTestCase {
    func testShowsTheFingerRightAwayButSendsNothingUntilTheVolumeIsConfirmed() {
        let drag = VolumeDrag(isZone2: false, shownStart: 60, limit: 80)
        drag.offset = 5
        XCTAssertEqual(drag.volume, 65)
        XCTAssertNil(drag.nextToSend())

        // It was turned down to 30 in the meantime: 65 would be a very loud surprise.
        drag.confirm(start: 30)
        XCTAssertEqual(drag.volume, 35)
        XCTAssertEqual(drag.nextToSend(), 35)
        XCTAssertNil(drag.nextToSend(), "sent already")
    }

    func testSendsNothingWhenTheVolumeCantBeConfirmed() {
        let drag = VolumeDrag(isZone2: false, shownStart: 60, limit: 80)
        drag.offset = 5
        drag.confirm(start: nil)
        XCTAssertNil(drag.nextToSend())
        drag.hasEnded = true
        XCTAssertTrue(drag.isFinished)
    }

    func testStaysWithinTheLimits() {
        let drag = VolumeDrag(isZone2: false, shownStart: nil, limit: 70)
        XCTAssertNil(drag.volume)
        drag.confirm(start: 60)
        drag.offset = 50
        XCTAssertEqual(drag.nextToSend(), 70)
        drag.offset = -90
        XCTAssertEqual(drag.nextToSend(), 0)
    }

    func testAFlickThatEndsBeforeTheConfirmationStillCounts() {
        let drag = VolumeDrag(isZone2: true, shownStart: 40, limit: 80)
        drag.offset = -3.4
        drag.hasEnded = true
        XCTAssertFalse(drag.isFinished)
        drag.confirm(start: 40)
        XCTAssertEqual(drag.nextToSend(), 37, "zone 2 only does whole steps")
        XCTAssertFalse(drag.isFinished)
        drag.answered()
        XCTAssertTrue(drag.isFinished)
    }

    func testATapDoesNotSetTheVolume() {
        let drag = VolumeDrag(isZone2: false, shownStart: 40, limit: 80)
        drag.confirm(start: 40)
        XCTAssertNil(drag.nextToSend())
    }

    func testSnapshotIsOnlyLoadedForItsOwnReceiver() throws {
        let name = "VolumeDragTests.snapshot"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let snapshot = ReceiverSnapshot(host: "10.0.0.1", volume: 48.5, isMuted: false, volumeMax: 70, nowPlaying: .init(song: "Song", artist: "Artist"))
        snapshot.save(to: defaults)
        XCTAssertEqual(ReceiverSnapshot.load(host: "10.0.0.1", from: defaults), snapshot)
        XCTAssertNil(ReceiverSnapshot.load(host: "10.0.0.2", from: defaults))
    }

    // MARK: Cold start, through the real screen

    private func startApp(receiver: FakeReceiver) throws -> (HomeViewController, () -> [String]) {
        var transports = [FakeTransport]()
        let device = Receiver.Device(friendlyName: "Test", manufacturer: "Denon", modelDescription: nil, modelName: nil, modelNumber: nil)
        let timing = DenonConnection.Timing(connectTimeout: 0.5, commandTimeout: 0.2, probeTimeout: 0.2, foregroundProbeTimeout: 0.2, optionalCommandTimeout: 0.2, reconnectDelay: 0.02, maxReconnectDelay: 0.1)
        AppDelegate.shared.denon = DenonController(receiver: Receiver(ipAddress: "192.0.2.1", device: device), timing: timing) { _, port, _ in
            let transport = FakeTransport(receiver: receiver)
            if port == 1255 {
                transport.failureOnStart = POSIXError(.ECONNREFUSED)
            } else {
                transports.append(transport)
            }
            return transport
        }
        let storyboard = UIStoryboard(name: "Main", bundle: Bundle(for: HomeViewController.self))
        let controller = try XCTUnwrap(self.homeViewController(in: storyboard))
        controller.loadViewIfNeeded()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        return (controller, { transports.first?.sent ?? [] })
    }

    private func homeViewController(in storyboard: UIStoryboard) throws -> HomeViewController? {
        let navigation = try XCTUnwrap(storyboard.instantiateInitialViewController() as? UINavigationController)
        let root = try XCTUnwrap(navigation.viewControllers.first)
        var found: HomeViewController?
        root.loadViewIfNeeded()
        UIView.performWithoutAnimation { root.performSegue(withIdentifier: "segueToHome", sender: nil) }
        found = navigation.viewControllers.last as? HomeViewController
        navigation.setViewControllers([], animated: false)
        return found
    }

    private func stop(_ controller: HomeViewController) {
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        AppDelegate.shared.denon = nil
        UserDefaults.standard.removeObject(forKey: "receiverSnapshot.v1")
    }

    func testColdStartAsksEverythingOnceAndNeverLooksPoweredOff() throws {
        UserDefaults.standard.set(true, forKey: "hvc.firstRun200")
        let (controller, sent) = try self.startApp(receiver: FakeReceiver())
        var wasCovered = false
        let observation = controller.powerCoverView.observe(\.isHidden, options: [.new]) { _, change in
            if change.newValue == false { wasCovered = true }
        }
        defer { observation.invalidate() }

        self.waitUntil("everything read") { sent().last == "PSMULTEQ: ?" && self.isLoaded }

        XCTAssertEqual(sent(), ["ZM?", "MV?", "MU?", "SI?", "MS?", "Z2?", "Z2MU?", "PSMULTEQ: ?"])
        XCTAssertFalse(wasCovered)
        XCTAssertTrue(controller.coverView.isHidden)
        XCTAssertEqual(ReceiverSnapshot.load(host: "192.0.2.1")?.volume, 45)
        self.stop(controller)
    }

    func testAReceiverThatIsOffStillGetsThePowerCover() throws {
        let receiver = FakeReceiver()
        receiver.update { $0.mainPower = false; $0.zone2Power = false }
        let (controller, _) = try self.startApp(receiver: receiver)
        self.waitUntil("power cover") { !controller.powerCoverView.isHidden && self.isLoaded }
        XCTAssertNil(ReceiverSnapshot.load(host: "192.0.2.1"))
        self.stop(controller)
    }

    func testTheLastKnownStateIsShownButNotTakenForTheReceivers() throws {
        ReceiverSnapshot(host: "192.0.2.1", volume: 60, isMuted: false, volumeMax: 98, nowPlaying: .init(song: "Song", artist: "Artist")).save()
        let receiver = FakeReceiver()
        receiver.update { $0.ignoredCommands = ["ZM?"] }
        let (controller, _) = try self.startApp(receiver: receiver)
        XCTAssertTrue(controller.coverView.isHidden)
        XCTAssertTrue(controller.volumeLabel.text?.contains("-20.0 dB") == true)
        XCTAssertNil(AppDelegate.shared.denon?.lastVolume)
        XCTAssertNotNil(controller.muteButton.image(for: .normal))
        self.stop(controller)
    }

    private final class FakePan: UIPanGestureRecognizer {
        var fakeState = UIGestureRecognizer.State.began
        var y: CGFloat = 0
        override var state: UIGestureRecognizer.State {
            get { return self.fakeState }
            set { self.fakeState = newValue }
        }
        override func translation(in view: UIView?) -> CGPoint { return CGPoint(x: 0, y: self.y) }
    }

    func testASwipeFromAnOutdatedVolumeStartsAtTheRealOne() throws {
        let receiver = FakeReceiver()
        let (controller, sent) = try self.startApp(receiver: receiver)
        self.waitUntil("loaded") { self.isLoaded }
        receiver.update { $0.mainVolume = 20 } // turned down without the app hearing of it: it still shows 45
        let before = sent().count

        let pan = FakePan()
        controller.panBeginning = true
        controller.handlePanGesture(pan)
        pan.fakeState = .changed
        pan.y = -controller.volumeBackgroundView.bounds.height * 0.05
        controller.handlePanGesture(pan)
        XCTAssertEqual(Array(sent().dropFirst(before).filter { $0 != "MV?" }), [], "nothing before the real volume is known")
        pan.fakeState = .ended
        controller.handlePanGesture(pan)

        self.waitUntil("volume set") { receiver.snapshot.mainVolume > 20 }
        self.spin(0.1)
        XCTAssertLessThan(receiver.snapshot.mainVolume, 26)
        let step = sent().dropFirst(before).filter { $0.hasPrefix("MV") && $0 != "MV?" }
        XCTAssertEqual(step.count, 1)
        XCTAssertTrue(controller.volumeLabel.text?.contains("\(receiver.snapshot.mainVolume - 80) dB") == true, "shows what the receiver has: \(controller.volumeLabel.text ?? "")")
        self.stop(controller)
    }

    func testAZone2SwipeStartsAtZone2sRealVolume() throws {
        let receiver = FakeReceiver()
        let (controller, sent) = try self.startApp(receiver: receiver)
        self.waitUntil("loaded") { self.isLoaded }
        XCTAssertEqual(AppDelegate.shared.denon?.zone2Volume, 40)
        receiver.update { $0.zone2Volume = 15 } // the app still thinks it's 40
        let before = sent().count

        let pan = FakePan()
        controller.z2PanGesture = pan
        controller.panBeginning = true
        controller.handlePanGesture(pan)
        pan.y = -controller.z2BackgroundView.bounds.height * 0.05
        pan.fakeState = .ended
        controller.handlePanGesture(pan)

        self.waitUntil("volume set") { receiver.snapshot.zone2Volume > 15 }
        self.spin(0.1)
        XCTAssertLessThan(receiver.snapshot.zone2Volume, 21)
        XCTAssertEqual(sent().dropFirst(before).first, "Z2?")
        XCTAssertEqual(receiver.snapshot.mainVolume, 45)
        self.stop(controller)
    }

    func testAZonesVolumeOnlyCountsAsCurrentOnceReportedOnThisConnection() throws {
        let receiver = FakeReceiver()
        receiver.update { $0.ignoredCommands = ["Z2?"] }
        let (controller, _) = try self.startApp(receiver: receiver)
        let denon = try XCTUnwrap(AppDelegate.shared.denon)
        XCTAssertFalse(denon.isVolumeCurrent(isZone2: false))
        self.waitUntil("loaded") { self.isLoaded }
        XCTAssertTrue(denon.isVolumeCurrent(isZone2: false))
        XCTAssertFalse(denon.isVolumeCurrent(isZone2: true))
        denon.connect()
        XCTAssertFalse(denon.isVolumeCurrent(isZone2: false))
        self.stop(controller)
    }

    func testPowerOffThatCouldNotBeSentLeavesItOn() throws {
        let (controller, _) = try self.startApp(receiver: FakeReceiver())
        self.waitUntil("loaded") { self.isLoaded }
        let denon = try XCTUnwrap(AppDelegate.shared.denon)
        denon.disconnect()
        denon.canReconnect = false
        var answers = 0
        denon.togglePowerState(isZone2: false) { state in
            XCTAssertNil(state)
            answers += 1
        }
        self.spin(CONNECTION_DELAY + 0.2)
        XCTAssertEqual(answers, 1)
        XCTAssertEqual(denon.lastPower, true)
        self.stop(controller)
    }

    func testThePowerCoverStaysDuringAReconnectInStandby() throws {
        let receiver = FakeReceiver()
        receiver.update { $0.mainPower = false; $0.ignoredCommands = ["Z2?"] } // no zone 2
        let (controller, _) = try self.startApp(receiver: receiver)
        self.waitUntil("power cover") { !controller.powerCoverView.isHidden && self.isLoaded }
        var wasUncovered = false
        let observation = controller.powerCoverView.observe(\.isHidden, options: [.new]) { _, change in
            if change.newValue == true { wasUncovered = true }
        }
        defer { observation.invalidate() }
        AppDelegate.shared.denon?.connect()
        self.waitUntil("loading again") { AppDelegate.shared.denon?.isLoadingState == true }
        self.waitUntil("loaded again") { self.isLoaded }
        XCTAssertFalse(wasUncovered)
        self.stop(controller)
    }

    func testTheLastKnownStateGoesAwayWhenTheReceiverDoesNotAnswerEverything() throws {
        ReceiverSnapshot(host: "192.0.2.1", volume: 60, isMuted: false, volumeMax: 98, source: "NET").save()
        let receiver = FakeReceiver()
        receiver.update { $0.ignoredCommands = ["SI?"] }
        let (controller, _) = try self.startApp(receiver: receiver)
        XCTAssertLessThan(controller.volumeLabel.alpha, 1)
        self.waitUntil("given up", timeout: 8) { controller.volumeLabel.alpha == 1 }
        XCTAssertTrue(controller.volumeLabel.text?.contains("-35.0 dB") == true, "what the receiver did answer")
        XCTAssertEqual(controller.sourcesButton.title(for: .normal), "__")
        self.stop(controller)
    }

    private var isLoaded: Bool {
        return AppDelegate.shared.denon?.lastPower != nil && AppDelegate.shared.denon?.isLoadingState == false
    }
}
