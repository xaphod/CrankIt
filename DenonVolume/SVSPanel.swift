//
//  SVSPanel.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit

/// The bottom of the screen when there's an SVS sub: a button to connect to it or, once connected, its volume. That's
/// a slider that moves in steps of 1 dB, between buttons that step it down and up.
class SVSPanel: UIView {
    static let height: CGFloat = 58

    enum Content {
        case connect
        case volume
    }
    private(set) var content = Content.connect

    /// false: the volume is the last known one, and can't be changed for now. Only the controls are disabled. The panel
    /// still has to catch their touches, or those would reach what's behind it: the receiver's volume.
    var isVolumeEnabled = true {
        didSet {
            guard self.isVolumeEnabled != oldValue else { return }
            self.volumeInputs.forEach { $0.isEnabled = self.isVolumeEnabled }
            UIView.animate(withDuration: 0.2) {
                self.volumeControls.alpha = self.isVolumeEnabled ? 1 : 0.4
            }
        }
    }
    private var volumeInputs = [UIControl]()

    /// The user wants to connect to a sub.
    var onConnect: (() -> Void)?

    /// The user picked a new volume.
    var onChange: ((Double) -> Void)?

    private let connectButton = UIButton(type: .system)
    private let volumeControls = UIView()
    private let slider = UISlider()
    private let label = UILabel()
    private let feedback = UISelectionFeedbackGenerator()
    private var volume = SVSProtocol.volumeRange.lowerBound

    override init(frame: CGRect) {
        super.init(frame: frame)

        self.label.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        self.label.textAlignment = .center
        self.label.isAccessibilityElement = false // the slider says the same

        self.slider.minimumValue = Float(SVSProtocol.volumeRange.lowerBound)
        self.slider.maximumValue = Float(SVSProtocol.volumeRange.upperBound)
        self.slider.minimumTrackTintColor = Colors.reverseTint
        self.slider.accessibilityLabel = "Subwoofer volume"
        self.slider.addTarget(self, action: #selector(self.sliderMoved), for: .valueChanged)
        self.slider.addTarget(self, action: #selector(self.sliderReleased), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let down = self.stepButton(image: "arrowtriangle.left.fill", label: "Subwoofer down 1 dB", action: #selector(self.stepDown))
        let up = self.stepButton(image: "arrowtriangle.right.fill", label: "Subwoofer up 1 dB", action: #selector(self.stepUp))
        let row = UIStackView(arrangedSubviews: [down, self.slider, up])
        self.volumeInputs = [down, self.slider, up]
        row.alignment = .center
        row.spacing = 4

        self.connectButton.setTitle("Connect to SVS...", for: .normal)
        self.connectButton.titleLabel?.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        self.connectButton.tintColor = Colors.reverseTint
        self.connectButton.addTarget(self, action: #selector(self.connectPressed), for: .touchUpInside)

        [self.connectButton, self.volumeControls].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            self.addSubview($0)
        }
        [row, self.label].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            self.volumeControls.addSubview($0)
        }
        NSLayoutConstraint.activate([
            self.heightAnchor.constraint(equalToConstant: SVSPanel.height),
            self.connectButton.centerXAnchor.constraint(equalTo: self.centerXAnchor),
            self.connectButton.centerYAnchor.constraint(equalTo: self.centerYAnchor),
            self.connectButton.heightAnchor.constraint(equalToConstant: 44),
            self.volumeControls.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            self.volumeControls.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.volumeControls.topAnchor.constraint(equalTo: self.topAnchor),
            self.volumeControls.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: self.volumeControls.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: self.volumeControls.trailingAnchor),
            row.topAnchor.constraint(equalTo: self.volumeControls.topAnchor),
            row.heightAnchor.constraint(equalToConstant: 44),
            self.label.centerXAnchor.constraint(equalTo: self.volumeControls.centerXAnchor),
            self.label.bottomAnchor.constraint(equalTo: self.volumeControls.bottomAnchor, constant: -3),
        ])
        self.show(.connect, animated: false)
        self.show(self.volume)
    }

    required init?(coder: NSCoder) {
        fatalError("not used from a storyboard")
    }

    func show(_ content: Content, animated: Bool) {
        self.content = content
        let work = {
            self.connectButton.isHidden = content != .connect
            self.volumeControls.isHidden = content != .volume
        }
        if animated {
            UIView.transition(with: self, duration: 0.25, options: .transitionCrossDissolve, animations: work)
        } else {
            work()
        }
    }

    @objc private func connectPressed() {
        self.onConnect?()
    }

    /// Shows the volume the sub reported, unless the user is moving the slider.
    func update(volume: Double, animated: Bool) {
        guard !self.slider.isTracking || !self.isVolumeEnabled else { return }
        self.volume = volume
        self.show(volume, animated: animated)
    }

    private func stepButton(image: String, label: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: image), for: .normal)
        button.tintColor = Colors.reverseTint
        button.accessibilityLabel = label
        button.addTarget(self, action: action, for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }

    @objc private func sliderMoved() {
        self.pick(Double(self.slider.value))
    }

    @objc private func sliderReleased() {
        guard self.isVolumeEnabled else { return } // the connection was lost during the touch
        // A report that came in during the touch wasn't shown. Setting the volume again brings the two together.
        self.onChange?(self.volume)
    }

    @objc private func stepDown() {
        self.pick(self.volume - 1, animated: true)
    }

    @objc private func stepUp() {
        self.pick(self.volume + 1, animated: true)
    }

    private func pick(_ value: Double, animated: Bool = false) {
        guard self.isVolumeEnabled else { return }
        let range = SVSProtocol.volumeRange
        let volume = min(max(value.rounded(), range.lowerBound), range.upperBound)
        self.show(volume, animated: animated) // even if it's the same: the thumb has to go back to its notch
        guard volume != self.volume else { return }
        self.volume = volume
        self.feedback.selectionChanged()
        self.onChange?(volume)
    }

    private func show(_ volume: Double, animated: Bool = false) {
        self.slider.setValue(Float(volume), animated: animated)
        let text = volume == volume.rounded() ? "\(Int(volume)) dB" : "\(volume) dB"
        self.label.text = "SVS " + text
        self.slider.accessibilityValue = text
    }
}
