//
//  SVSPanelTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

final class SVSPanelTests: XCTestCase {
    private final class FakeTouch: UITouch {
        let touched: UIView
        init(_ touched: UIView) { self.touched = touched }
        override var view: UIView? { return self.touched }
        override func location(in view: UIView?) -> CGPoint { return self.touched.convert(CGPoint(x: self.touched.bounds.midX, y: self.touched.bounds.midY), to: view) }
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        return view.subviews.flatMap { [$0 as? T].compactMap { $0 } + self.views(type, in: $0) }
    }

    func testTheSliderMovesInWholeDecibelsAndReportsEachOnce() throws {
        let view = SVSPanel()
        var picked = [Double]()
        view.onChange = { picked.append($0) }
        view.update(volume: -20, animated: false)
        let slider = try XCTUnwrap(self.views(UISlider.self, in: view).first)
        for value: Float in [-20.4, -19.4, -19.2, -18.1] {
            slider.value = value
            slider.sendActions(for: .valueChanged)
            XCTAssertEqual(slider.value, slider.value.rounded())
        }
        XCTAssertEqual(picked, [-19, -18])
    }

    func testTheButtonsStepOneDecibelAndStopAtTheEnds() throws {
        let view = SVSPanel()
        var picked = [Double]()
        view.onChange = { picked.append($0) }
        let buttons = self.views(UIButton.self, in: view).filter { $0.accessibilityLabel?.contains("1 dB") == true }
        XCTAssertEqual(buttons.count, 2)
        view.update(volume: -1, animated: false)
        buttons[1].sendActions(for: .touchUpInside)
        buttons[1].sendActions(for: .touchUpInside)
        view.update(volume: -59, animated: false)
        buttons[0].sendActions(for: .touchUpInside)
        buttons[0].sendActions(for: .touchUpInside)
        XCTAssertEqual(picked, [0, -60])
    }

    func testWhileReconnectingTheVolumeShowsButCannotBeChanged() throws {
        let panel = SVSPanel(frame: CGRect(x: 0, y: 0, width: 360, height: SVSPanel.height))
        panel.show(.volume, animated: false)
        panel.update(volume: -14, animated: false)
        panel.layoutIfNeeded()
        var picked = [Double]()
        panel.onChange = { picked.append($0) }
        let slider = try XCTUnwrap(self.views(UISlider.self, in: panel).first)
        let steps = self.views(UIButton.self, in: panel).filter { $0.accessibilityLabel?.contains("1 dB") == true }

        panel.isVolumeEnabled = false
        XCTAssertEqual(slider.value, -14)
        for control in [slider] + steps as [UIControl] {
            XCTAssertFalse(control.isEnabled)
            // Falling through would change the receiver's volume
            let hit = panel.hitTest(control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: panel), with: nil)
            XCTAssertTrue(hit?.isDescendant(of: panel) == true)
        }
        // The connection was lost with the finger on the slider
        slider.value = -5
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchCancel)
        XCTAssertEqual(picked, [])

        panel.update(volume: -20, animated: false) // changed elsewhere in the meantime
        panel.isVolumeEnabled = true
        steps[1].sendActions(for: .touchUpInside)
        XCTAssertEqual(picked, [-19])
    }

    func testShowsEitherTheConnectButtonOrTheVolume() throws {
        let panel = SVSPanel()
        var connects = 0
        panel.onConnect = { connects += 1 }
        let button = try XCTUnwrap(self.views(UIButton.self, in: panel).first { $0.title(for: .normal) == "Connect to SVS..." })
        let slider = try XCTUnwrap(self.views(UISlider.self, in: panel).first)
        let controls = try XCTUnwrap(slider.superview?.superview)
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(controls.isHidden)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(connects, 1)
        panel.show(.volume, animated: false)
        XCTAssertTrue(button.isHidden)
        XCTAssertFalse(controls.isHidden)
    }

    func testSubsAreListedUntilTheyHaveNotBeenSeenForAWhile() {
        let (left, right) = (UUID(), UUID())
        let start = Date()
        var list = SVSSubList()
        list.seen(id: left, name: "LEFTSUB", at: start)
        list.seen(id: right, name: nil, at: start)
        list.seen(id: left, name: nil, at: start + 20)
        XCTAssertEqual(list.subs, [SVSSub(id: left, name: "LEFTSUB"), SVSSub(id: right, name: "SVS subwoofer")])
        list.removeExpired(at: start + 20)
        XCTAssertEqual(list.subs.count, 2)
        list.removeExpired(at: start + 30)
        XCTAssertEqual(list.subs.map { $0.id }, [left])
    }

    func testSubsWithTheSameNameCanBeToldApart() {
        var list = SVSSubList()
        list.seen(id: UUID(), name: "SUB")
        XCTAssertEqual(list.title(for: list.subs[0]), "SUB")
        list.seen(id: UUID(), name: "SUB")
        XCTAssertNotEqual(list.title(for: list.subs[0]), list.title(for: list.subs[1]))
    }

    /// The gestures that change the receiver's volume cover the whole screen.
    func testTouchesOnTheSubControlsDoNotReachTheReceiverGestures() throws {
        let storyboard = UIStoryboard(name: "Main", bundle: Bundle(for: HomeViewController.self))
        let navigation = try XCTUnwrap(storyboard.instantiateInitialViewController() as? UINavigationController)
        let root = try XCTUnwrap(navigation.viewControllers.first)
        AppDelegate.shared.denon = DenonController(demoMode: true)
        navigation.loadViewIfNeeded()
        root.loadViewIfNeeded()
        UIView.performWithoutAnimation { root.performSegue(withIdentifier: "segueToHome", sender: nil) }
        let controller = try XCTUnwrap(navigation.viewControllers.last as? HomeViewController)
        controller.loadViewIfNeeded()
        let svsPanel = try XCTUnwrap(self.views(SVSPanel.self, in: controller.view).first)
        let gestures: [UIGestureRecognizer] = [controller.mainPanGesture, controller.tapGesture, controller.longPressGesture]
        for gesture in gestures {
            for touched in [svsPanel] + self.views(UIView.self, in: svsPanel) {
                XCTAssertFalse(controller.gestureRecognizer(gesture, shouldReceive: FakeTouch(touched)))
            }
            XCTAssertTrue(controller.gestureRecognizer(gesture, shouldReceive: FakeTouch(controller.volumeBackgroundView)))
        }
        AppDelegate.shared.denon = nil
    }
}
