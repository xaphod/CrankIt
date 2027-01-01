//
//  HomeViewController.swift
//  DenonVolume
//
//  Created by Tim Carr on 4/29/20.
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit
import SDWebImage

class HomeViewController: UIViewController {
    /// The zone the buttons (on screen and the phone's) control. Setting it also updates the zone segment, so
    /// the two can't disagree.
    var zone: Int {
        get { AppDelegate.shared.zone }
        set {
            AppDelegate.shared.zone = newValue
            self.zoneSegment.selectedSegmentIndex = newValue == 2 ? 0 : 1
            self.multiEqButton.isEnabled = newValue == 1
            self.updateSource(source: newValue == 2 ? self.denon?.zone2Source : self.denon?.lastSource, isZone2: newValue == 2)
        }
    }
    
    var denon: DenonController? {
        get {
            return AppDelegate.shared.denon
        }
        set {
            AppDelegate.shared.denon = newValue
        }
    }
    
    var panSlowly = false {
        didSet {
            let isMuted = self.zone == 2 ? self.denon?.zone2Mute : self.denon?.lastMute
            let isPoweredOff = self.zone == 2 ? self.denon?.zone2Power == false : self.denon?.lastPower == false
            if isMuted == true || isPoweredOff {
                return
            }
            let bgView = self.zone == 2 ? self.z2BackgroundView : self.volumeBackgroundView
            let fgView = self.zone == 2 ? self.z2ForegroundView : self.volumeForegroundView
            bgView!.layer.borderColor = panSlowly ? Colors.yellow.cgColor : Colors.reverseTint.cgColor
            fgView!.backgroundColor = panSlowly ? Colors.yellow : Colors.reverseTint
        }
    }
    var panBeginning = false
    private var drag: VolumeDrag?
    var volumeHeightConstraint: NSLayoutConstraint?
    
    let panSlowlyMultiplier: CGFloat = 4.0
    var minimumVolume: Double {
        get { self.denon?.minimumVolume ?? 40 }
    }
    var lowPreset: Double {
        get {
            if UserDefaults.standard.value(forKey: "hvc.lowPreset") == nil { return 40.0 }
            return UserDefaults.standard.double(forKey: "hvc.lowPreset")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "hvc.lowPreset")
        }
    }
    var medPreset: Double {
        get {
            if UserDefaults.standard.value(forKey: "hvc.medPreset") == nil { return 50.0 }
            return UserDefaults.standard.double(forKey: "hvc.medPreset")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "hvc.medPreset")
        }
    }
    var highPreset: Double {
        get {
            if UserDefaults.standard.value(forKey: "hvc.highPreset") == nil { return 60.0 }
            return UserDefaults.standard.double(forKey: "hvc.highPreset")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "hvc.highPreset")
        }
    }
    
    enum VolumeDisplayStyle: String {
        case db
        case zeroBottom
    }
    var volumeDisplayStyle: VolumeDisplayStyle {
        get {
            guard let styleStr = UserDefaults.standard.value(forKey: "hvc.volumeDisplayStyle") as? String, let style = VolumeDisplayStyle.init(rawValue: styleStr) else { return .db }
            return style
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "hvc.volumeDisplayStyle")
        }
    }
    
    let VOLUME_CORNER_RADIUS: CGFloat = 30.0
    fileprivate var impactFeedbackHeavy: UIImpactFeedbackGenerator!
    fileprivate var selectionFeedback: UISelectionFeedbackGenerator!
    
    private var masterBottomConstraintTouched = false
    @IBOutlet weak var masterBottomConstraintForVolumeControls: NSLayoutConstraint?
    private let heosHeight: CGFloat = 140
    private var heosBottomConstraint: NSLayoutConstraint?

    // SVS sub
    private let svsPanel = SVSPanel()
    private var svsBottomConstraint: NSLayoutConstraint?
    private var isSVSShown = false
    private var buttonSpacing: CGFloat = 0
    private var fittedHeight: CGFloat = 0
    
    @IBOutlet var buttons: [UIButton]!
    @IBOutlet weak var muteButton: UIButton!
    @IBOutlet var mainPanGesture: UIPanGestureRecognizer!
    @IBOutlet var z2PanGesture: UIPanGestureRecognizer!
    @IBOutlet var tapGesture: UITapGestureRecognizer!
    @IBOutlet var longPressGesture: UILongPressGestureRecognizer!
    
    @IBOutlet weak var volumeBackgroundView: UIView!
    @IBOutlet weak var volumeForegroundView: UIView!
    
    @IBOutlet weak var z2BackgroundView: UIView!
    @IBOutlet weak var z2ForegroundView: UIView!
    var z2VolumeHeightConstraint: NSLayoutConstraint?

    /// What the previous launch showed, until the receiver has told us how things are.
    private var snapshot: ReceiverSnapshot?
    private var nowPlaying: ReceiverSnapshot.NowPlaying?
    /// How long to connect behind the last known state before covering it with "Connecting...".
    private let coverDelay = 1.5
    private var coverWork: DispatchWorkItem?
    private var progressTimer: Timer?
    @IBOutlet weak var z2VolumeLabel: UILabel!
    
    @IBOutlet weak var buttonsStackview: UIStackView!
    @IBOutlet weak var surroundModeLabel: UILabel!
    @IBOutlet weak var volumeLabel: UILabel!
    @IBOutlet weak var volButtonHigh: UIButton!
    @IBOutlet weak var volButtonMed: UIButton?
    @IBOutlet weak var volButtonLow: UIButton?
    @IBOutlet weak var powerButton: UIButton!
    @IBOutlet weak var powerCoverView: UIView!
    @IBOutlet weak var powerCoverButton: UIButton!
    @IBOutlet weak var limitButton: UIButton!
    @IBOutlet weak var limitLineView: UIView!
    @IBOutlet weak var debugLabel: UILabel!
    @IBOutlet weak var coverView: UIView!
    @IBOutlet weak var sourcesButton: UIButton!
    @IBOutlet weak var settingsButton: UIButton!
    @IBOutlet weak var multiEqButton: UIButton!
    @IBOutlet weak var zoneSegment: UISegmentedControl!
    
    // HEOS
    fileprivate weak var heosStackview: UIStackView?
    fileprivate weak var heosImageview: UIImageView?
    fileprivate weak var heosTopLabel: UILabel?
    fileprivate weak var heosBottomLabel: UILabel?
    fileprivate weak var heosPlayButton: UIButton?
    fileprivate weak var heosProgressView: UIProgressView?
    
    override func viewDidLoad() {
        super.viewDidLoad()
        DLog("UIScreen.main height = \(UIScreen.main.bounds.height)")
        if UIScreen.main.bounds.height < 665 { // iPhone SE1 / iphone 5S: 568
            self.buttonsStackview.spacing = 10
            self.volButtonMed?.removeFromSuperview()
        } else if UIScreen.main.bounds.height < 668 { // iphone 8 / SE2: 667
            self.buttonsStackview.spacing = 20
            self.volButtonMed?.removeFromSuperview()
        }
        
        self.buttonSpacing = self.buttonsStackview.spacing
        self.addSVSPanel()
        
        self.debugLabel.text = ""
        self.mainPanGesture.delegate = self
        self.z2PanGesture.delegate = self
        self.tapGesture.delegate = self
        self.longPressGesture.delegate = self
        self.volumeForegroundView.clipsToBounds = true
        self.volumeBackgroundView.clipsToBounds = true
        self.z2ForegroundView.clipsToBounds = true
        self.z2BackgroundView.clipsToBounds = true
        
        let feedbackStyle: UIImpactFeedbackGenerator.FeedbackStyle
        if #available(iOS 13.0, *) {
            feedbackStyle = .rigid
            self.powerButton.setImage(UIImage.init(systemName: "power"), for: .normal)
        } else {
            feedbackStyle = .heavy
            self.powerButton.setImage(UIImage.init(named: "power"), for: .normal)
        }
        let impactHeavy = UIImpactFeedbackGenerator.init(style: feedbackStyle)
        let selectFeedback = UISelectionFeedbackGenerator.init()
        self.impactFeedbackHeavy = impactHeavy
        self.selectionFeedback = selectFeedback
        
        if #available(iOS 13.0, *) {
            self.multiEqButton.setTitle(nil, for: .normal)
            self.settingsButton.setTitle(nil, for: .normal)
            self.debugLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            self.volumeLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            self.z2VolumeLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            self.surroundModeLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            self.powerCoverView.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
            self.volButtonLow?.setTitle(nil, for: .normal)
            self.volButtonLow?.setImage(UIImage.init(systemName: "speaker.1.fill"), for: .normal)
            self.volButtonMed?.setTitle(nil, for: .normal)
            self.volButtonMed?.setImage(UIImage.init(systemName: "speaker.2.fill"), for: .normal)
            self.volButtonHigh.setTitle(nil, for: .normal)
            self.volButtonHigh.setImage(UIImage.init(systemName: "speaker.3.fill"), for: .normal)
        } else {
            self.surroundModeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            self.volumeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            self.z2VolumeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            self.debugLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            self.powerCoverView.backgroundColor = UIColor.white.withAlphaComponent(0.9)
        }
        self.surroundModeLabel.text = self.denon?.lastSurroundMode ?? "__"
        self.volumeLabel.text = "__"
        self.z2VolumeLabel.text = "__"
        self.sourcesButton.setTitle("__", for: .normal)
        self.muteButton.setImage(UIImage.init(systemName: "speaker.slash.fill"), for: .normal)
        self.setColors()
        self.limitButton.alpha = 0
        self.limitLineView.alpha = 0
        // The zone outlives this screen (it's in AppDelegate) while the segment always loads on the main zone:
        // start every receiver on the main zone.
        self.zone = 1
        self.snapshot = self.denon.flatMap { $0.demoMode ? nil : ReceiverSnapshot.load(host: $0.host) }
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        NotificationCenter.default.addObserver(self, selector: #selector(self.appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.appDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.appWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.volumeChangedByButtons(notification:)), name: .volumeChangedByButton, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.nowPlayingChanged(notification:)), name: .nowPlayingChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.svsChanged), name: .svsChanged, object: nil)
        self.updateSVS(animated: false)
        Logging.debugLabelAll = false
        //        Logging.debugLabel = self.debugLabel
        UIApplication.shared.isIdleTimerDisabled = true
        self.denon?.hvc = self
        self.updateStackviewConstraints()
        self.showSnapshot()
        self.startConnection()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        self.saveSnapshot()
        self.coverWork?.cancel()
        self.coverWork = nil
        self.progressTimer?.invalidate()
        self.drag = nil
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: .svsChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: .volumeChangedByButton, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        UIApplication.shared.isIdleTimerDisabled = false
        Logging.debugLabel = nil
        self.denon?.canReconnect = false
        self.denon?.disconnect()
        self.denon?.hvc = nil
        self.denon = nil
    }
    
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard UIApplication.shared.applicationState != .background else { return }
        self.setColors()
        // Re-apply the known mute state's colors. Without a state, updateMuteState asks the receiver, and the
        // traits change on every trip to the background and back: that put a read in front of the connection
        // check when coming back.
        if let muted = self.denon?.lastMute {
            self.updateMuteState(muteState: muted, isZone2: false)
        }
        if let muted = self.denon?.zone2Mute {
            self.updateMuteState(muteState: muted, isZone2: true)
        }
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        self.volumeBackgroundView.layer.borderWidth = 8
        self.volumeBackgroundView.layer.cornerRadius = VOLUME_CORNER_RADIUS
        self.z2BackgroundView.layer.borderWidth = 4
        self.z2BackgroundView.layer.cornerRadius = 20
        if self.fittedHeight != self.view.bounds.height {
            self.fittedHeight = self.view.bounds.height
            self.fitButtons()
            // The bars' heights are in points
            if self.snapshot != nil {
                self.drawSnapshotVolumes()
            } else {
                self.updateVolume(nil, isZone2: false)
                self.updateVolume(nil, isZone2: true)
            }
        }
    }
    
    var didEverResign = false
    private var isInBackground = false
    /// Playing silence keeps the app running in the background: don't animate what nobody sees.
    @objc fileprivate func appDidEnterBackground() {
        self.isInBackground = true
        self.progressTimer?.invalidate()
    }

    private var didCheckConnection = false
    /// Comes well before becoming active, which waits for the animation.
    @objc fileprivate func appWillEnterForeground() {
        self.isInBackground = false
        self.songProgressChanged()
        self.didCheckConnection = true
        self.denon?.applicationDidBecomeActive()
    }

    @objc fileprivate func appDidBecomeActive() {
        DLog("*** became active")
        if !self.didEverResign { return }
        if self.didCheckConnection {
            self.didCheckConnection = false
            return
        }
        self.denon?.applicationDidBecomeActive()
    }
    
    @objc fileprivate func appWillResignActive() {
        self.didEverResign = true
        self.didCheckConnection = false
        self.saveSnapshot()
        self.panSlowly = false
    }
    
    private func startConnection() {
        DLog("HVC startConnection: calling denon.connect()")
        denon?.connect()
    }

    /// Called by DenonController each time a connection, the first one or a reconnect, has read the receiver's state.
    func initialStateLoaded(_ initialState: DenonController.InitialState) {
        assert(Thread.current.isMainThread)
        self.endSnapshot()
        // initialState holds main zone values
        self.updateVolume(initialState.volume, isZone2: false)
        self.updateMuteState(muteState: initialState.isMuted, isZone2: false)
        self.updateSource(source: initialState.source, isZone2: false)
        if let dc = self.denon {
            if let vol = dc.zone2Volume {
                self.updateVolume(vol, isZone2: true)
            }
            if let muted = dc.zone2Mute {
                self.updateMuteState(muteState: muted, isZone2: true)
            }
            self.updateSource(source: dc.zone2Source, isZone2: true)
        }
        self.updatePowerCoverView()
    }

    func connectionStateChanged(isConnected: Bool) {
        self.updatePowerCoverView()
        if isConnected {
            DLog("***: hiding coverView")
            self.coverWork?.cancel()
            self.coverWork = nil
            self.coverView.isHidden = true
        } else {
            self.coverSoon()
        }
    }

    /// Reconnecting mostly takes a fraction of a second: only cover the controls when it doesn't.
    private func coverSoon() {
        guard self.coverWork == nil, self.coverView.isHidden else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.coverWork = nil
            self?.coverView.isHidden = false
        }
        self.coverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + self.coverDelay, execute: work)
    }

    /// Zone 2 and the rest have been read too.
    func stateFullyLoaded() {
        self.updatePowerCoverView()
        self.saveSnapshot()
        if !AppDelegate.isRunningUnitTests {
            AppDelegate.shared.svs.start()
        }
    }

    /// The receiver is connected, but didn't answer everything. Show what is known, and nothing from last time.
    func stateLoadingFailed() {
        guard let dc = self.denon, self.snapshot != nil else {
            self.updatePowerCoverView()
            return
        }
        self.endSnapshot()
        self.setColors()
        if dc.lastVolume == nil {
            self.volumeLabel.text = "__"
            self.setBar(to: self.minimumVolume, volumeMax: dc.volumeMax, isZone2: false)
        }
        if dc.zone2Volume == nil {
            self.z2VolumeLabel.text = "__"
            self.setBar(to: self.minimumVolume, volumeMax: dc.volumeMax, isZone2: true)
        }
        if dc.lastSource == nil {
            self.sourcesButton.setTitle("__", for: .normal)
        }
        self.updateSurroundMode()
        if let muted = dc.lastMute {
            self.updateMuteState(muteState: muted, isZone2: false)
        }
        if let muted = dc.zone2Mute {
            self.updateMuteState(muteState: muted, isZone2: true)
        }
        self.updateVolume(nil, isZone2: false)
        self.updateVolume(nil, isZone2: true)
        self.updatePowerCoverView()
    }

    // LAST KNOWN STATE
    func saveSnapshot() {
        // Off, or not known yet: what's saved already is of more use next time.
        guard let dc = self.denon, !dc.demoMode, self.snapshot == nil, dc.lastPower == true, let volume = dc.lastVolume else { return }
        ReceiverSnapshot(
            host: dc.host,
            volume: volume,
            isMuted: dc.lastMute == true,
            volumeMax: dc.volumeMax,
            source: dc.lastSource?.displayShort,
            surroundMode: dc.lastSurroundMode == nil ? nil : self.surroundModeLabel.text,
            zone2Volume: dc.zone2Volume,
            isZone2Active: dc.zone2Power == true && dc.zone2Mute != true,
            nowPlaying: self.nowPlaying.flatMap { $0.song.isEmpty && $0.artist.isEmpty ? nil : $0 }
        ).save()
    }

    private var snapshotViews: [UIView?] {
        return [self.volumeBackgroundView, self.volumeForegroundView, self.z2BackgroundView, self.z2ForegroundView, self.volumeLabel, self.z2VolumeLabel, self.surroundModeLabel, self.sourcesButton]
    }

    private func showSnapshot() {
        guard let snapshot = self.snapshot else { return }
        self.coverView.isHidden = true
        self.powerCoverView.isHidden = true
        self.coverSoon()
        self.snapshotViews.forEach { $0?.alpha = 0.4 }
        if let source = snapshot.source, !source.isEmpty {
            self.sourcesButton.setTitle(source, for: .normal)
        }
        self.surroundModeLabel.text = snapshot.surroundMode ?? "__"
        if let nowPlaying = snapshot.nowPlaying {
            self.addHEOSDisplayComponents() // in place from the start, or it would push everything up a moment later
            self.show(nowPlaying)
            self.heosStackview?.alpha = 0.4
        }
        self.drawSnapshotVolumes()
    }

    private func drawSnapshotVolumes() {
        guard let snapshot = self.snapshot else { return }
        let color = snapshot.isMuted ? Colors.darkGray : Colors.reverseTint
        self.volumeForegroundView.backgroundColor = color
        self.volumeBackgroundView.layer.borderColor = color.cgColor
        self.volumeLabel.text = "Main Zone\n" + (snapshot.isMuted ? "Muted" : self.volumeToString(vol: snapshot.volume))
        self.setBar(to: snapshot.volume, volumeMax: snapshot.volumeMax, isZone2: false)
        if let volume = snapshot.zone2Volume {
            let color = snapshot.isZone2Active ? Colors.reverseTint : Colors.darkGray
            self.z2ForegroundView.backgroundColor = color
            self.z2BackgroundView.layer.borderColor = color.cgColor
            self.z2VolumeLabel.text = "Zone 2\n" + (snapshot.isZone2Active ? self.volumeToString(vol: volume) : "OFF")
            self.setBar(to: volume, volumeMax: snapshot.volumeMax, isZone2: true)
        }
        self.view.layoutIfNeeded()
    }

    private func endSnapshot() {
        guard self.snapshot != nil else { return }
        self.snapshot = nil
        UIView.animate(withDuration: 0.2) {
            self.snapshotViews.forEach { $0?.alpha = 1 }
        }
        // HEOS has a connection of its own. If that doesn't work out, don't leave an old song there.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self, self.nowPlaying == nil, self.heosStackview != nil else { return }
            self.show(.init(song: "", artist: "", artURL: nil))
        }
    }
    
    var stackviewConstraint: NSLayoutConstraint?
    func updateStackviewConstraints() {
        self.stackviewConstraint?.isActive = false
        let constraint = self.buttonsStackview.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor, constant: -20)
        constraint.isActive = true
        self.stackviewConstraint = constraint
    }
    
    private func setColors() {
        self.buttons.forEach {
            $0.tintColor = Colors.tint
            $0.setTitleColor(Colors.tint, for: .normal)
        }
        self.settingsButton.tintColor = Colors.reverseTint
        self.settingsButton.setTitleColor(Colors.reverseTint, for: .normal)
        self.volumeBackgroundView.backgroundColor = Colors.tint
        self.volumeBackgroundView.layer.borderColor = Colors.reverseTint.cgColor
        self.volumeForegroundView.backgroundColor = Colors.reverseTint
        self.z2BackgroundView.backgroundColor = Colors.tint
        
        // assume zone 2 is off until we learn it isn't
        self.z2BackgroundView.layer.borderColor = Colors.darkGray.cgColor
        self.z2ForegroundView.backgroundColor = Colors.darkGray
        
        self.volButtonLow?.backgroundColor = Colors.green
        self.volButtonMed?.backgroundColor = Colors.yellow
        self.volButtonHigh.backgroundColor = Colors.orange
    }
    
    @IBAction func multiEqButtonPressed(_ sender: UIButton) {
        let alert = UIAlertController.init(title: "MultiEQ Setting", message: nil, preferredStyle: .actionSheet)
        alert.popoverPresentationController?.sourceView = sender.superview
        alert.popoverPresentationController?.sourceRect = sender.frame
        MultiEQSetting.values.forEach { (eq) in
            alert.addAction(UIAlertAction.init(title: eq.displayLong, style: .default, handler: { (_) in
                eq.setValue(denon: self.denon, nil)
            }))
        }
        alert.addAction(UIAlertAction.init(title: "Cancel", style: .cancel, handler: nil))
        self.present(alert, animated: true, completion: nil)
    }
    
    @IBAction func reconnectPressed(_ sender: Any) {
        self.startConnection()
    }
    
    @IBAction func settingsButtonPressed(_ sender: UIButton) {
        self.openAlertSettings(sender: sender)
    }
    
    @IBAction func discoveryPressed(_ sender: Any) {
        self.navigationController?.popViewController(animated: true)
    }
    
    @objc func volumeChangedByButtons(notification: Notification) {
        guard let userInfo = notification.userInfo, let v = userInfo["volume"] as? Double else {
            assert(false)
            return
        }
        self.selectionFeedback.selectionChanged()
        self.updateVolume(v, isZone2: self.zone == 2)
    }
    
    @IBAction func setVolLow(_ sender: Any) {
        self.denon?.setVolume(self.lowPreset, isZone2: self.zone == 2) { (v, _) in
            self.selectionFeedback.selectionChanged()
            self.updateVolume(v, isZone2: self.zone == 2)
        }
    }
    @IBAction func setVolMedium(_ sender: Any) {
        self.denon?.setVolume(self.medPreset, isZone2: self.zone == 2) { (v, _) in
            self.selectionFeedback.selectionChanged()
            self.updateVolume(v, isZone2: self.zone == 2)
        }
    }
    @IBAction func setVolHigh(_ sender: Any) {
        self.denon?.setVolume(self.highPreset, isZone2: self.zone == 2) { (v, _) in
            self.selectionFeedback.selectionChanged()
            self.updateVolume(v, isZone2: self.zone == 2)
        }
    }
    
    @IBAction func sourcesButtonPressed(_ sender: Any) {
        let alert = UIAlertController.init(title: "Select Source", message: "Not all sources are available on all receivers.", preferredStyle: .actionSheet)
        InputSourceSetting.Input.allCases.map { InputSourceSetting.init(input: $0, isZone2: self.zone == 2) }.forEach { source in
            guard source.isHidden == false && source.input != .unknown else { return }
            alert.addAction(UIAlertAction.init(title: source.displayLong, style: .default, handler: { (_) in
                source.setValue(denon: self.denon) { (err) in
                    if let _ = err {
                        self.showTryAgainAlert()
                        return
                    }
                    self.updateSource(source: source, isZone2: self.zone == 2)
                }
            }))
        }
        alert.addAction(UIAlertAction.init(title: "Cancel", style: .cancel, handler: nil))
        alert.popoverPresentationController?.sourceView = self.sourcesButton.superview
        alert.popoverPresentationController?.sourceRect = self.sourcesButton.frame
        self.present(alert, animated: true, completion: nil)
    }
    
    @IBAction func muteButtonPressed(_ sender: Any) {
        self.denon?.toggleMuteState(isZone2: self.zone == 2) { (err) in
            if err == nil {
                self.impactFeedbackHeavy.impactOccurred()
            }
            self.updateMuteState(muteState: self.zone == 2 ? self.denon?.zone2Mute : self.denon?.lastMute, isZone2: self.zone == 2)
        }
    }
    
    @IBAction func powerButtonLongPressed(_ sender: UILongPressGestureRecognizer) {
        self.denon?.setPowerToStandby()
    }
    
    @IBAction func powerCoverButtonPressed(_ sender: UIButton) {
        self.zone = 1
        self.powerButtonPressed(sender)
    }
    
    @IBAction func powerButtonPressed(_ sender: UIButton) {
        guard let dc = self.denon else { return }
        self.buttons.forEach { $0.isEnabled = false }
        
        dc.togglePowerState(isZone2: self.zone == 2) { (initialState) in
            guard let initialState = initialState else {
                self.buttons.forEach { $0.isEnabled = true }
                self.showTryAgainAlert()
                return
            }
            self.impactFeedbackHeavy.impactOccurred()
            self.updateVolume(initialState.volume, isZone2: false)
            if let vol = dc.zone2Volume {
                self.updateVolume(vol, isZone2: true)
            }
            self.updateMuteState(muteState: initialState.isMuted, isZone2: false)
            if let muted = dc.zone2Mute {
                self.updateMuteState(muteState: muted, isZone2: true)
            }
            self.updateSource(source: initialState.source, isZone2: self.zone == 2)
            self.updatePowerCoverView()
            self.buttons.forEach { $0.isEnabled = true }
        }
    }
    
    func powerStateDidUpdate() {
        DLog("powerStateDidUpdate()")
        guard let dc = self.denon else { return }
        self.updateVolume(dc.lastVolume, isZone2: false)
        self.updateVolume(dc.zone2Volume, isZone2: true)
        // Not known: that asks the receiver, unless it's about to tell us anyway.
        if dc.lastMute != nil || !dc.isLoadingState {
            self.updateMuteState(muteState: dc.lastMute, isZone2: false)
        }
        if dc.zone2Mute != nil || (dc.hasZone2 && !dc.isLoadingState) {
            self.updateMuteState(muteState: dc.zone2Mute, isZone2: true)
        }
        self.updateSource(source: self.zone == 2 ? dc.zone2Source : dc.lastSource, isZone2: self.zone == 2)
        self.updatePowerCoverView()
    }
    
    private func updatePowerCoverView() {
        guard let dc = self.denon else { return }
        // Only when it's known to be off, not while we're still asking for the first time.
        self.powerCoverView.isHidden = dc.lastPower != false || dc.zone2Power == true || (dc.isLoadingState && !dc.hasLoadedState)
    }
    
    @IBAction func limitButtonPressed(_ sender: Any) {
        self.changeVolumeLimit()
    }
    
    func updateSource(source: InputSourceSetting?, isZone2: Bool) {
        guard let source = source else { return }
        if (self.zone == 1 && isZone2) || (self.zone == 2 && !isZone2) { return }
        if source.displayShort.count == 0 {
            self.sourcesButton.setTitle("SRC", for: .normal)
            return
        }
        self.sourcesButton.setTitle(source.displayShort, for: .normal)
    }
    
    func updateSurroundMode() {
        assert(Thread.current.isMainThread)
        if let surround = self.denon?.lastSurroundMode, let eq = self.denon?.lastEQ {
            self.surroundModeLabel.text = eq.displayLong + ", " + surround
        } else if let surround = self.denon?.lastSurroundMode {
            self.surroundModeLabel.text = surround
        } else if let eq = self.denon?.lastEQ {
            self.surroundModeLabel.text = eq.displayLong
        } else {
            self.surroundModeLabel.text = "__"
        }
    }
    
    /// Sets the height of a zone's bar. Takes effect with the next layout.
    private func setBar(to volume: Double, volumeMax: Double, isZone2: Bool) {
        let bgHeight = (isZone2 ? self.z2BackgroundView : self.volumeBackgroundView)!.bounds.height
        let fraction = max(0, (volume - self.minimumVolume) / (volumeMax - self.minimumVolume))
        let height = CGFloat(fraction) * bgHeight
        if let constraint = isZone2 ? self.z2VolumeHeightConstraint : self.volumeHeightConstraint {
            if constraint.constant != height {
                constraint.constant = height
            }
            return
        }
        let constraint = (isZone2 ? self.z2ForegroundView : self.volumeForegroundView)!.heightAnchor.constraint(equalToConstant: height)
        constraint.isActive = true
        if isZone2 {
            self.z2VolumeHeightConstraint = constraint
        } else {
            self.volumeHeightConstraint = constraint
        }
    }

    func updateVolume(_ volume: Double?, isZone2: Bool) {
        if let drag = self.drag, drag.isZone2 == isZone2 {
            return // the bar is following the finger; the receiver's answers lag behind it
        }
        let zoneText = isZone2 ? "Zone 2\n" : "Main Zone\n"
        let isMuted = isZone2 ? self.denon?.zone2Mute : self.denon?.lastMute
        self.view.layoutIfNeeded()
        assert(Thread.current.isMainThread)
        if self.denon?.verbose ?? false { DLog("HVC updateVolume: \(String(describing: volume)), isMuted=\(String(describing: isMuted)), isZone2=\(isZone2)") }
        let volumeLabel = isZone2 ? self.z2VolumeLabel : self.volumeLabel
        if isMuted == true {
            volumeLabel?.text = zoneText + "Muted"
        }
        let powerBool = isZone2 ? self.denon?.zone2Power : self.denon?.lastPower
        if powerBool == false {
            // For this case we want show same state of the volume slider as when it is muted; that will happen in updateMuteState()
            volumeLabel?.text = zoneText + "OFF"
        }
        
        guard let volume = volume ?? (isZone2 ? self.denon?.zone2Volume : self.denon?.lastVolume) else { return }
        if isMuted != true && powerBool != false {
            volumeLabel?.text = zoneText + self.volumeToString(vol: volume)
        }
        self.setBar(to: volume, volumeMax: self.denon?.volumeMax ?? 98, isZone2: isZone2)
        UIView.animate(withDuration: 0.1) {
            self.view.layoutIfNeeded()
            if !isZone2 {
                self.showLimit(self.volumeIsMax(volume) && powerBool != false)
            }
        }
    }

    private func showLimit(_ show: Bool) {
        self.limitLineView.alpha = show ? 1 : 0
        self.limitButton.alpha = show ? 1 : 0
    }

    private func drawDrag(_ drag: VolumeDrag) {
        // Muted, the volume can't be changed.
        guard (drag.isZone2 ? self.denon?.zone2Mute : self.denon?.lastMute) != true, let volume = drag.volume else { return }
        (drag.isZone2 ? self.z2VolumeLabel : self.volumeLabel)?.text = (drag.isZone2 ? "Zone 2\n" : "Main Zone\n") + self.volumeToString(vol: volume)
        self.setBar(to: volume, volumeMax: self.denon?.volumeMax ?? 98, isZone2: drag.isZone2)
        if !drag.isZone2 {
            self.showLimit(self.volumeIsMax(volume))
        }
    }

    private func sendDrag(_ drag: VolumeDrag) {
        guard let volume = drag.nextToSend() else { return }
        self.denon?.setVolume(volume, isZone2: drag.isZone2) { [weak self] (_, err) in
            if let err = err, self?.denon?.verbose ?? false { DLog("pan setVolume, ERROR: \(err)") }
            drag.answered()
            self?.finishDrag(drag)
        }
    }

    /// Back to showing what the receiver reports, once it has answered the last change.
    private func finishDrag(_ drag: VolumeDrag) {
        guard drag === self.drag, drag.isFinished else { return }
        self.drag = nil
        self.updateVolume(nil, isZone2: drag.isZone2)
    }
    
    func updateMuteState(muteState: Bool? = nil, isZone2: Bool) {
        let work: (Bool?, Error?)->Void = { (muted, error) in
            let mutedImage: UIImage
            if #available(iOS 13.0, *) {
                mutedImage = UIImage.init(systemName: "speaker.slash.fill")!
            } else {
                mutedImage = UIImage.init(named: "mute_on")!
            }
            
            guard let muted = muted else {
                DLog("updateMuteState ERROR: \(String(describing: error))")
                return
            }
            self.muteButton.setImage(mutedImage, for: .normal)
            
            let powerBool = isZone2 ? self.denon?.zone2Power : self.denon?.lastPower
            let fgView = isZone2 ? self.z2ForegroundView : self.volumeForegroundView
            let bgView = isZone2 ? self.z2BackgroundView : self.volumeBackgroundView
            fgView!.backgroundColor = powerBool == false || muted ? Colors.darkGray : Colors.reverseTint
            bgView!.layer.borderColor = powerBool == false || muted ? Colors.darkGray.cgColor : Colors.reverseTint.cgColor
            self.updateVolume(isZone2 ? self.denon?.zone2Volume : self.denon?.lastVolume, isZone2: isZone2)
        }
        if let muteState = muteState {
            work(muteState, nil)
            return
        }
        self.denon?.readMuteState() { [weak self] (error) in
            work(isZone2 ? self?.denon?.zone2Mute : self?.denon?.lastMute, error)
        }
    }
    
    @IBAction func zoneSegmentChanged(_ sender: UISegmentedControl) {
        if sender.selectedSegmentIndex == 0 {
            self.zone = 2
        } else if sender.selectedSegmentIndex == 1 {
            self.zone = 1
        }
    }
    
    // DOUBLE TAP TO MUTE
    @IBAction func handleDoubleTap(_ sender: UITapGestureRecognizer) {
        self.muteButtonPressed(sender)
    }
    
    @IBAction func handleZ2BGTap(_ sender: UITapGestureRecognizer) {
        self.zone = 2
    }
    
    @IBAction func handleZ1BGTap(_ sender: UITapGestureRecognizer) {
        self.zone = 1
    }
    
    // does have ended state
    @IBAction func handleLongPress(_ sender: UILongPressGestureRecognizer) {
        switch sender.state {
        case .began:
            self.panSlowly = true
            self.impactFeedbackHeavy?.impactOccurred()
        case .ended:
            self.panSlowly = false
        default:
            break
        }
    }
    
    @IBAction func handlePanGesture(_ gesture: UIPanGestureRecognizer) {
        let isZone2 = gesture == self.z2PanGesture
        let powerBool = isZone2 ? self.denon?.zone2Power : self.denon?.lastPower
        
        if self.panBeginning {
            self.panBeginning = false
            self.drag = nil
            if powerBool != false {
                self.beginDrag(isZone2: isZone2)
            }
        } else if gesture.state == .ended, powerBool != false {
            self.selectionFeedback.selectionChanged()
        }

        guard let drag = self.drag, drag.isZone2 == isZone2 else { return }
        if [.ended, .cancelled, .failed].contains(gesture.state) {
            drag.hasEnded = true
        }
        
        if powerBool != false {
            let coords = gesture.translation(in: nil)
            let bgView = isZone2 ? self.z2BackgroundView : self.volumeBackgroundView
            var heightRange = bgView!.bounds.height
            if self.panSlowly {
                heightRange *= self.panSlowlyMultiplier
            }
            let percentOfFullVolumeRange = (-coords.y / heightRange)
            drag.offset = Double(percentOfFullVolumeRange) * ((self.denon?.volumeMax ?? 98) - self.minimumVolume)
            if let volume = drag.volume, self.volumeIsMax(volume) || ((volume-2.0)...volume).contains(self.minimumVolume) {
                self.impactFeedbackHeavy.impactOccurred()
            }
            self.drawDrag(drag)
            self.sendDrag(drag)
        }
        self.finishDrag(drag)
    }

    private func beginDrag(isZone2: Bool) {
        guard let denon = self.denon else { return }
        self.selectionFeedback.selectionChanged()
        let drag = VolumeDrag(isZone2: isZone2, shownStart: isZone2 ? denon.zone2Volume : denon.lastVolume, limit: min(denon.maxAllowedSafeVolume, denon.volumeMax))
        self.drag = drag
        denon.readVolume(isZone2: isZone2) { [weak self] (volume) in
            guard let self = self, drag === self.drag else { return } // another swipe has started since
            drag.confirm(start: volume)
            self.drawDrag(drag)
            self.sendDrag(drag)
            self.finishDrag(drag)
        }
    }
    
    fileprivate func volumeIsMax(_ v: Double) -> Bool {
        if self.denon?.maxAllowedSafeVolume == self.denon?.volumeMax { return false }
        if let max = self.denon?.maxAllowedSafeVolume, ((v...(v+4.0)).contains(max) || v > max) {
            return true
        }
        return false
    }
    
    private func volumeToString(vol: Double) -> String {
        switch self.volumeDisplayStyle {
        case .db:
            return "\(vol-80) dB"
        case .zeroBottom:
            return "\(vol)"
        }
    }
    
    // NOW PLAYING
    @objc func nowPlayingChanged(notification: Notification) {
        guard
            let userInfo = notification.userInfo,
            let song = userInfo[NowPlayingMediaNotificationKeys.song] as? String,
            let artist = userInfo[NowPlayingMediaNotificationKeys.artist] as? String
        else {
            assert(false)
            return
        }
        
        // optionals
        // let album = userInfo[NowPlayingMediaNotificationKeys.album] as? String
        let mediaUrl = userInfo[NowPlayingMediaNotificationKeys.mediaUrl] as? URL
        
        // An idle player reports nothing: no point making room for an empty panel (on iPhone it costs two preset
        // buttons). Once it's there, it shows whatever comes.
        if song.isEmpty && artist.isEmpty && !self.masterBottomConstraintTouched {
            return
        }
        self.addHEOSDisplayComponents()
        
        let nowPlaying = ReceiverSnapshot.NowPlaying(song: song, artist: artist, artURL: mediaUrl)
        self.nowPlaying = nowPlaying
        self.show(nowPlaying)
    }
    
    private func show(_ nowPlaying: ReceiverSnapshot.NowPlaying) {
        self.heosImageview?.sd_setImage(with: nowPlaying.artURL)
        self.heosTopLabel?.text = nowPlaying.artist
        self.heosBottomLabel?.text = nowPlaying.song
        self.heosStackview?.alpha = 1
    }

    private func addHEOSDisplayComponents() {
        if self.masterBottomConstraintTouched {
            return
        }
        self.masterBottomConstraintTouched = true
        self.updateBottomSpace() // move up volume controls for now playing view
        
        // remove two butons from main/right buttons so the power button isn't right near heos controls
        if UIDevice.current.userInterfaceIdiom != .pad {
            self.volButtonMed?.removeFromSuperview()
            self.volButtonLow?.removeFromSuperview()
        }
        
        // HORIZONTAL stackview
        let container = UIStackView.init()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.axis = .horizontal
        container.distribution = .fill
        container.spacing = 6
        container.translatesAutoresizingMaskIntoConstraints = false
        self.view.insertSubview(container, belowSubview: self.powerCoverView)
        self.heosStackview = container
        let bottomConstraint = container.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -8 - self.svsSpace)
        self.heosBottomConstraint = bottomConstraint
        var constraints = [
            container.leadingAnchor.constraint(equalTo: self.view.leadingAnchor, constant: 8),
            bottomConstraint,
            container.trailingAnchor.constraint(equalTo: self.view.trailingAnchor, constant: -8),
            container.heightAnchor.constraint(equalToConstant: self.heosHeight - 18)
        ]
        
        let albumView = UIView.init()
        let imageview = UIImageView.init()
        imageview.translatesAutoresizingMaskIntoConstraints = false
        albumView.addSubview(imageview)

        let albumArtButton = UIButton.init()
        albumArtButton.translatesAutoresizingMaskIntoConstraints = false
        albumArtButton.addTarget(self, action: #selector(self.heosAlbumArtTouched(_:)), for: .touchUpInside)
        albumView.addSubview(albumArtButton)
        
        self.heosImageview = imageview
        constraints += [
            albumView.widthAnchor.constraint(equalTo: albumView.heightAnchor, multiplier: 1),
            albumArtButton.leadingAnchor.constraint(equalTo: albumView.leadingAnchor),
            albumArtButton.trailingAnchor.constraint(equalTo: albumView.trailingAnchor),
            albumArtButton.topAnchor.constraint(equalTo: albumView.topAnchor),
            albumArtButton.bottomAnchor.constraint(equalTo: albumView.bottomAnchor),
            imageview.leadingAnchor.constraint(equalTo: albumView.leadingAnchor),
            imageview.trailingAnchor.constraint(equalTo: albumView.trailingAnchor),
            imageview.topAnchor.constraint(equalTo: albumView.topAnchor),
            imageview.bottomAnchor.constraint(equalTo: albumView.bottomAnchor),
        ]
        container.addArrangedSubview(albumView)

        // rightView has labels, controls
        let rightView = UIView.init()
        container.addArrangedSubview(rightView)
        
        let topLabel = UILabel.init()
        topLabel.translatesAutoresizingMaskIntoConstraints = false
        let bottomLabel = UILabel.init()
        bottomLabel.translatesAutoresizingMaskIntoConstraints = false
        if #available(iOS 13.0, *) {
            topLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            bottomLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        } else {
            topLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
            bottomLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
        }
        rightView.addSubview(topLabel)
        rightView.addSubview(bottomLabel)
        self.heosTopLabel = topLabel
        self.heosBottomLabel = bottomLabel
        
        let buttonStack = UIStackView.init()
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .horizontal
        buttonStack.spacing = 4
        rightView.addSubview(buttonStack)
        constraints += [
            buttonStack.centerYAnchor.constraint(equalTo: imageview.centerYAnchor),
            buttonStack.leadingAnchor.constraint(equalTo: rightView.leadingAnchor, constant: 4),
            buttonStack.heightAnchor.constraint(equalToConstant: 52),
            buttonStack.trailingAnchor.constraint(lessThanOrEqualTo: rightView.trailingAnchor),
        ]
        
        let prevButton = UIButton.init()
        prevButton.translatesAutoresizingMaskIntoConstraints = false
        prevButton.layer.cornerRadius = 26
        prevButton.setImage(UIImage.init(named: "skip-back-circle")!.sd_tintedImage(with: Colors.reverseTint), for: .normal)
        prevButton.addTarget(self, action: #selector(self.prevButtonPressed(_:)), for: .touchUpInside)
        constraints.append(prevButton.widthAnchor.constraint(equalToConstant: 52))
        buttonStack.addArrangedSubview(prevButton)
        
        let playButton = UIButton.init()
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.layer.cornerRadius = 26
        playButton.setImage(self.playPauseImage(playState: self.denon?.heosHandler.playState ?? .pause), for: .normal) // the state may already be known
        playButton.addTarget(self, action: #selector(self.playPauseButtonPressed(_:)), for: .touchUpInside)
        constraints.append(playButton.widthAnchor.constraint(equalToConstant: 52))
        buttonStack.addArrangedSubview(playButton)
        self.heosPlayButton = playButton
        
        let nextButton = UIButton.init()
        nextButton.translatesAutoresizingMaskIntoConstraints = false
        nextButton.layer.cornerRadius = 26
        nextButton.setImage(UIImage.init(named: "skip-forward-circle")!.sd_tintedImage(with: Colors.reverseTint), for: .normal)
        nextButton.addTarget(self, action: #selector(self.nextButtonPressed(_:)), for: .touchUpInside)
        constraints.append(nextButton.widthAnchor.constraint(equalToConstant: 52))
        buttonStack.addArrangedSubview(nextButton)
        
        // how far through the song: display only, HEOS can't seek
        let progressView = UIProgressView.init(progressViewStyle: .bar)
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progressTintColor = Colors.reverseTint
        progressView.trackTintColor = Colors.reverseTint.withAlphaComponent(0.2)
        progressView.isUserInteractionEnabled = false
        progressView.accessibilityLabel = "Song progress"
        progressView.alpha = 0
        rightView.addSubview(progressView)
        constraints += [
            progressView.bottomAnchor.constraint(equalTo: buttonStack.topAnchor, constant: -10),
            progressView.leadingAnchor.constraint(equalTo: rightView.leadingAnchor, constant: 8),
            progressView.trailingAnchor.constraint(equalTo: buttonStack.trailingAnchor, constant: -6), // where the last button's circle ends
            progressView.heightAnchor.constraint(equalToConstant: 2),
        ]
        self.heosProgressView = progressView
        self.songProgressChanged() // may already be known

        // label constraints
        constraints += [
            bottomLabel.bottomAnchor.constraint(equalTo: rightView.bottomAnchor, constant: 1),
            bottomLabel.leadingAnchor.constraint(equalTo: rightView.leadingAnchor, constant: 8),
            bottomLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightView.trailingAnchor, constant: 0),
            topLabel.bottomAnchor.constraint(equalTo: bottomLabel.topAnchor, constant: -4),
            topLabel.leadingAnchor.constraint(equalTo: rightView.leadingAnchor, constant: 8),
            topLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightView.trailingAnchor, constant: 0),
        ]
        
        NSLayoutConstraint.activate(constraints)
        self.view.setNeedsLayout()
        self.view.layoutIfNeeded()
        self.fitButtons()
    }
    
    // SVS SUB
    private var svsSpace: CGFloat { return self.isSVSShown ? SVSPanel.height : 0 }
    
    private func addSVSPanel() {
        self.svsPanel.translatesAutoresizingMaskIntoConstraints = false
        self.svsPanel.alpha = 0
        self.svsPanel.isHidden = true
        self.svsPanel.onChange = { AppDelegate.shared.svs.setVolume($0) }
        self.svsPanel.onConnect = { [weak self] in
            self?.present(SVSPickerViewController.sheet(svs: AppDelegate.shared.svs), animated: true)
        }
        self.view.insertSubview(self.svsPanel, belowSubview: self.powerCoverView)
        let bottom = self.svsPanel.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: SVSPanel.height)
        self.svsBottomConstraint = bottom
        NSLayoutConstraint.activate([
            bottom,
            self.svsPanel.leadingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            self.svsPanel.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        ])
    }
    
    @objc private func svsChanged() {
        self.updateSVS(animated: true)
    }
    
    /// Shows the volume of the connected sub (dimmed while getting it back), or a button to connect when there's a sub to choose. The panel slides
    /// in when there's something to show, and out when there no longer is.
    private func updateSVS(animated: Bool) {
        let svs = AppDelegate.shared.svs
        let showVolume = svs.isConnected || svs.isReconnecting
        let show = showVolume || svs.hasChoice
        if let volume = svs.volume ?? svs.reconnectingVolume {
            self.svsPanel.update(volume: volume, animated: animated && self.isSVSShown)
        }
        if showVolume {
            self.svsPanel.isVolumeEnabled = svs.isConnected // after showing what the sub reported
        }
        let content: SVSPanel.Content = showVolume ? .volume : .connect
        if show, content != self.svsPanel.content { // when sliding out, keep what's there
            self.svsPanel.show(content, animated: animated && self.isSVSShown)
        }
        guard show != self.isSVSShown else { return }
        
        self.view.layoutIfNeeded()
        self.isSVSShown = show
        self.svsPanel.isHidden = false
        self.svsPanel.isUserInteractionEnabled = show
        self.svsBottomConstraint?.constant = show ? 0 : SVSPanel.height
        self.heosBottomConstraint?.constant = -8 - self.svsSpace
        self.updateBottomSpace()
        self.fitButtons()
        UIView.animate(withDuration: animated ? 0.35 : 0, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: {
            self.svsPanel.alpha = show ? 1 : 0
            self.view.layoutIfNeeded()
        }, completion: { _ in
            self.svsPanel.isHidden = !self.isSVSShown
        })
    }
    
    /// Makes room under the volume bars for what's shown there. The bars get shorter but keep their range, so what
    /// fills them shrinks along.
    private func updateBottomSpace() {
        guard let constraint = self.masterBottomConstraintForVolumeControls else { return }
        let space = (self.masterBottomConstraintTouched ? self.heosHeight : 18) + self.svsSpace
        let oldHeight = self.volumeBackgroundView.bounds.height
        let newHeight = oldHeight + constraint.constant - space
        constraint.constant = space
        guard oldHeight > 0, newHeight > 0 else { return }
        [self.volumeHeightConstraint, self.z2VolumeHeightConstraint].forEach { $0?.constant *= newHeight / oldHeight }
    }
    
    /// Keeps the buttons on the right clear of the sub's controls: closer together if need be, and on the smallest
    /// phones without the high preset.
    private func fitButtons() {
        self.volButtonHigh.isHidden = false
        guard self.isSVSShown else {
            self.buttonsStackview.spacing = self.buttonSpacing
            return
        }
        let bottomSpace = self.svsSpace + (self.heosStackview != nil && UIDevice.current.userInterfaceIdiom != .pad ? self.heosHeight : 0)
        let available = self.view.safeAreaLayoutGuide.layoutFrame.maxY - bottomSpace - self.buttonsStackview.frame.minY
        let spacing = { () -> CGFloat in
            let heights = self.buttonsStackview.arrangedSubviews.filter { !$0.isHidden }.map { $0.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height }
            return (available - heights.reduce(0, +)) / CGFloat(max(heights.count - 1, 1))
        }
        if spacing() < 4 {
            self.volButtonHigh.isHidden = true
        }
        self.buttonsStackview.spacing = max(4, min(self.buttonSpacing, spacing().rounded(.down)))
    }
    
    @objc func prevButtonPressed(_ sender: UIButton) {
        guard let denon = self.denon, let connection = denon.heosConnection else { return }
        denon.heosHandler.playPrevious(connection: connection)
        self.selectionFeedback.selectionChanged()
    }
    
    @objc func nextButtonPressed(_ sender: UIButton) {
        guard let denon = self.denon, let connection = denon.heosConnection else { return }
        denon.heosHandler.playNext(connection: connection)
        self.selectionFeedback.selectionChanged()
    }
    
    @objc func playPauseButtonPressed(_ sender: UIButton) {
        guard let denon = self.denon, let connection = denon.heosConnection else { return }
        if denon.heosHandler.playState == .play {
            denon.heosHandler.setPause(connection: connection)
        } else {
            denon.heosHandler.setPlay(connection: connection)
        }
        self.selectionFeedback.selectionChanged()
    }
    
    func updatePlayPauseButton(playState: DenonHEOSHandler.PlayState) {
        self.heosPlayButton?.setImage(self.playPauseImage(playState: playState), for: .normal)
    }

    /// HEOS reports the progress every few seconds. In between, the bar moves along by itself.
    func songProgressChanged() {
        self.progressTimer?.invalidate()
        guard let handler = self.denon?.heosHandler else { return }
        self.updateSongProgress(handler.progress(at: Date()))
        guard handler.progress != nil, handler.playState == .play, !self.isInBackground else { return }
        self.progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self = self, let handler = self.denon?.heosHandler else {
                timer.invalidate()
                return
            }
            self.updateSongProgress(handler.progress(at: Date()))
        }
    }

    /// Nil hides the bar: there's no telling how far along a radio station is.
    func updateSongProgress(_ progress: Float?) {
        guard let progressView = self.heosProgressView else { return }
        if let progress = progress {
            progressView.setProgress(progress, animated: false) // the steps are too small to see
        }
        let alpha: CGFloat = progress == nil ? 0 : 1
        guard progressView.alpha != alpha else { return }
        UIView.animate(withDuration: 0.25, delay: 0, options: .beginFromCurrentState) {
            progressView.alpha = alpha
        }
    }

    private func playPauseImage(playState: DenonHEOSHandler.PlayState) -> UIImage? {
        let name = playState == .play ? "pause-circle" : "play-circle" // so stop=pause
        return UIImage.init(named: name)?.sd_tintedImage(with: Colors.reverseTint)
    }
    
    @objc func heosAlbumArtTouched(_ sender: UIButton) {
        guard let image = self.heosImageview?.image else { return }
        let vc = AlbumArtViewController.init(image: image)
        self.present(vc, animated: true)
    }
}

extension HomeViewController : UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touched = touch.view, touched.isDescendant(of: self.svsPanel) {
            return false // or moving the sub's slider would move the receiver's volume too
        }
        let view = gestureRecognizer.view
        let loc = touch.location(in: view)
        let subview = view?.hitTest(loc, with: nil)
        if let subview = subview, subview.isKind(of: UIButton.self) {
            return false
        }
        // yes, everywhere except buttons
        return true
    }
    
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if !self.coverView.isHidden || !self.powerCoverView.isHidden {
            return false
        }
        
        if gestureRecognizer === self.mainPanGesture || gestureRecognizer == self.z2PanGesture {
            panBeginning = true
            self.impactFeedbackHeavy.prepare()
            self.selectionFeedback.prepare()
        }
        return true
    }
    
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if (gestureRecognizer == self.mainPanGesture || gestureRecognizer == self.z2PanGesture) && otherGestureRecognizer == self.longPressGesture {
            return true
        }
        if (otherGestureRecognizer == self.mainPanGesture || gestureRecognizer == self.z2PanGesture) && gestureRecognizer == self.longPressGesture {
            return true
        }
        return false
    }
}
