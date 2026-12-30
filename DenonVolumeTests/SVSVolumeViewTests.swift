//
//  SVSVolumeViewTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

final class SVSVolumeViewTests: XCTestCase {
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
        let view = SVSVolumeView()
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
        let view = SVSVolumeView()
        var picked = [Double]()
        view.onChange = { picked.append($0) }
        let buttons = self.views(UIButton.self, in: view)
        XCTAssertEqual(buttons.count, 2)
        view.update(volume: -1, animated: false)
        buttons[1].sendActions(for: .touchUpInside)
        buttons[1].sendActions(for: .touchUpInside)
        view.update(volume: -59, animated: false)
        buttons[0].sendActions(for: .touchUpInside)
        buttons[0].sendActions(for: .touchUpInside)
        XCTAssertEqual(picked, [0, -60])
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
        let svsView = try XCTUnwrap(self.views(SVSVolumeView.self, in: controller.view).first)
        let gestures: [UIGestureRecognizer] = [controller.mainPanGesture, controller.tapGesture, controller.longPressGesture]
        for gesture in gestures {
            for touched in [svsView] + self.views(UIView.self, in: svsView) {
                XCTAssertFalse(controller.gestureRecognizer(gesture, shouldReceive: FakeTouch(touched)))
            }
            XCTAssertTrue(controller.gestureRecognizer(gesture, shouldReceive: FakeTouch(controller.volumeBackgroundView)))
        }
        AppDelegate.shared.denon = nil
    }
}
