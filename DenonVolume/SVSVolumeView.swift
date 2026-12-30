//
//  SVSVolumeView.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit

/// The sub's volume: a slider that moves in steps of 1 dB, between buttons that step it down and up.
class SVSVolumeView: UIView {
    static let height: CGFloat = 56

    /// The user picked a new volume.
    var onChange: ((Double) -> Void)?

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
        row.alignment = .center
        row.spacing = 4

        [self.label, row].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            self.addSubview($0)
        }
        NSLayoutConstraint.activate([
            self.heightAnchor.constraint(equalToConstant: SVSVolumeView.height),
            self.label.topAnchor.constraint(equalTo: self.topAnchor),
            self.label.centerXAnchor.constraint(equalTo: self.centerXAnchor),
            row.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            row.heightAnchor.constraint(equalToConstant: 44),
        ])
        self.show(self.volume)
    }

    required init?(coder: NSCoder) {
        fatalError("not used from a storyboard")
    }

    /// Shows the volume the sub reported, unless the user is moving the slider.
    func update(volume: Double, animated: Bool) {
        guard !self.slider.isTracking else { return }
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
