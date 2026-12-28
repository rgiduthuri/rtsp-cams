// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

struct Surface: UIViewRepresentable {
    let source: ViewerSource
    let onClose: () -> Void
    func makeUIView(context: Context) -> Viewer { Viewer(source: source, onClose: onClose) }
    func updateUIView(_ view: Viewer, context: Context) {}
    static func dismantleUIView(_ view: Viewer, coordinator: ()) { view.playback.stop() }
}

final class Viewer: UIView, UIScrollViewDelegate {
    let scroll = UIScrollView()
    let scene = UIView()
    let grid = UIImageView()
    let video = UIView()
    let playback = StreamPlayback()
    private let source: ViewerSource
    private let onClose: () -> Void
    private var appeared = false
    private var streamHealthy = false
    private var previewScheduled = false
    let streamStatus = UILabel()
    let closeButton = UIButton(type: .system)
    let titleLabel = UILabel()
    private let photoButton = CaptureButton(kind: .photo)
    private let recordButton = CaptureButton(kind: .video)
    private let audioButton = UIButton(type: .system)
    private let captureStatus = UILabel()
    private var announcedCapture = ""
    private var captureMessageTimer: Timer?
    private weak var loginAlert: UIAlertController?
    var live = false
    let map = NavigatorView()
    let preview = UIImageView()
    let marker = UIView()
    var mapGrab = CGPoint.zero
    let bar = UIStackView()
    var previous = CGSize.zero
    var fill: CGFloat = 1
    var focus = CGPoint(x: 0.5, y: 0.5)
    var resizing = false
    // Logical scene in the camera's display shape (ViewportGeometry.scene(for:)).
    private(set) var sceneSize = ViewportGeometry.placeholder
    private var laidOutScene = CGSize.zero
    private var laidOutInsets = UIEdgeInsets.zero
    private var sourcePixels = CGSize.zero

    init(source: ViewerSource, onClose: @escaping () -> Void) {
        self.source = source
        self.onClose = onClose
        super.init(frame: .zero)
        backgroundColor = .black
        addSubview(scroll)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.delegate = self
        scroll.bounces = false
        scroll.bouncesZoom = false
        let size = ViewportGeometry.placeholder
        if case .camera(let camera) = source {
            // Last known shape avoids a visible re-layout; 16:9 is the common default.
            sceneSize = ViewportGeometry.scene(for: CameraPreviewStore.displaySize(for: camera.id) ?? CGSize(width: 16, height: 9))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        if case .grid = source {
        grid.image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            for col in 0..<16 {
                for row in 0..<6 {
                    UIColor(hue: 0.48 + CGFloat(col)/52, saturation: 0.65,
                            brightness: 0.76 - CGFloat(row)*0.08, alpha: 1).setFill()
                    let p = CGPoint(x: col*240, y: row*180)
                    ctx.fill(CGRect(origin: p, size: CGSize(width: 238, height: 178)))
                    ("\(col+1) · \(row+1)" as NSString).draw(at: CGPoint(x:p.x+24,y:p.y+60),
                        withAttributes: [.font:UIFont.monospacedDigitSystemFont(ofSize:48,weight:.bold),
                                         .foregroundColor:UIColor.white])
                }
            }
        }
        } else { grid.isHidden = true }
        // Scene, grid and video frames are set in layoutSubviews (applyScene).
        scene.clipsToBounds = true
        video.backgroundColor = .black
        video.isUserInteractionEnabled = false
        video.isHidden = true
        scene.addSubview(grid)
        scene.addSubview(video)
        scroll.addSubview(scene)
        let twice = UITapGestureRecognizer(target:self, action:#selector(zoom(_:)))
        twice.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(twice)
        let once = UITapGestureRecognizer(target:self, action:#selector(toggle))
        once.require(toFail: twice)
        scroll.addGestureRecognizer(once)
        addSubview(map)
        map.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        preview.image = grid.image
        preview.contentMode = .scaleAspectFit
        map.addSubview(preview)
        map.addSubview(marker)
        marker.isUserInteractionEnabled = false
        map.isAccessibilityElement = true
        map.accessibilityIdentifier = "RtspCams.navigator"
        map.accessibilityLabel = "Navigator"
        map.accessibilityHint = "Swipe up or down to pan left or right. Use actions to pan vertically or zoom."
        map.onAdjust = { [weak self] step in self?.pan(dx: CGFloat(step), dy: 0) }
        map.accessibilityCustomActions = [
            ("Pan Up", { [weak self] in self?.pan(dx: 0, dy: -1) }),
            ("Pan Down", { [weak self] in self?.pan(dx: 0, dy: 1) }),
            ("Zoom In", { [weak self] in self?.zoomBy(2) }),
            ("Zoom Out", { [weak self] in self?.zoomBy(0.5) }),
        ].map { name, run in UIAccessibilityCustomAction(name: name) { _ in run(); return true } }
        marker.layer.borderWidth = 2
        marker.layer.borderColor = Theme.accentUI.cgColor
        map.addGestureRecognizer(UIPanGestureRecognizer(target:self, action:#selector(moveMap(_:))))
        map.addGestureRecognizer(UITapGestureRecognizer(target:self, action:#selector(moveMap(_:))))
        addSubview(bar)
        bar.distribution = .fillEqually
        bar.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        bar.layer.cornerRadius = 16
        for title in ["Fit","Fill","Reset"] {
            let button = UIButton(type:.system)
            button.tintColor = .white
            button.setTitle(title, for:.normal)
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let point = title == "Reset" ? CGPoint(x:0.5,y:0.5) : self.focus
                self.scroll.zoomScale = title == "Fit" ? self.scroll.minimumZoomScale : self.fill
                self.seek(point)
            }, for:.touchUpInside)
            bar.addArrangedSubview(button)
        }
        closeButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        closeButton.layer.cornerRadius = 22
        closeButton.accessibilityLabel = "Close Viewer"
        closeButton.accessibilityIdentifier = "RtspCams.closeViewer"
        closeButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.playback.stop()
            self.onClose()
        }, for: .touchUpInside)
        addSubview(closeButton)
        audioButton.tintColor = .white
        audioButton.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        audioButton.layer.cornerRadius = 22
        audioButton.accessibilityIdentifier = "RtspCams.liveAudio"
        audioButton.isHidden = true
        audioButton.addAction(UIAction { [weak self] _ in
            self?.playback.toggleLiveAudio()
            self?.updateCaptureControls()
        }, for: .touchUpInside)
        addSubview(audioButton)
        titleLabel.text = source.title
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        titleLabel.layer.cornerRadius = 16
        titleLabel.clipsToBounds = true
        addSubview(titleLabel)
        streamStatus.isAccessibilityElement = true
        streamStatus.accessibilityIdentifier = "RtspCams.playback"
        streamStatus.textColor = .white
        streamStatus.font = .systemFont(ofSize: 12, weight: .medium)
        streamStatus.textAlignment = .center
        streamStatus.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        streamStatus.layer.cornerRadius = 6
        streamStatus.clipsToBounds = true
        streamStatus.isHidden = true
        addSubview(streamStatus)
        for (button, label, identifier) in [
            (photoButton, "Take Photo", "RtspCams.photo"),
            (recordButton, "Record Video", "RtspCams.record")
        ] {
            button.accessibilityLabel = label
            button.accessibilityIdentifier = identifier
            button.isHidden = true
            button.isEnabled = false
            addSubview(button)
        }
        photoButton.addAction(UIAction { [weak self] _ in self?.playback.takePhoto() }, for: .touchUpInside)
        recordButton.addAction(UIAction { [weak self] _ in self?.playback.toggleRecording() }, for: .touchUpInside)
        captureStatus.font = .systemFont(ofSize: 13, weight: .semibold)
        captureStatus.textAlignment = .center
        captureStatus.numberOfLines = 3 // explanations (e.g. keyframe, audio) must not be cut off
        captureStatus.textColor = .white
        captureStatus.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        captureStatus.layer.cornerRadius = 8
        captureStatus.clipsToBounds = true
        captureStatus.isHidden = true
        captureStatus.accessibilityIdentifier = "RtspCams.captureStatus"
        addSubview(captureStatus)
        playback.captureChanged = { [weak self] message in
            guard let self else { return }
            self.captureMessageTimer?.invalidate()
            self.captureStatus.text = message
            self.captureStatus.textColor = self.playback.isRecording ? .systemRed : .white
            self.captureStatus.isHidden = false
            self.setNeedsLayout() // height follows the message
            // Countdowns and the recording clock change every second: announce
            // only when the wording changes, not each new number.
            let wording = message.filter { !$0.isNumber }
            if wording != self.announcedCapture {
                self.announcedCapture = wording
                UIAccessibility.post(notification: .announcement, argument: message)
            }
            self.updateCaptureControls()
            if !self.playback.captureBusy {
                self.captureMessageTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.captureStatus.isHidden = true }
                }
            }
        }
        #if canImport(MobileVLCKit)
        playback.requestLogin = { [weak self] _, reply in
            guard let self else { reply(nil, nil); return }
            self.showLogin(reply: reply)
        }
        playback.cancelLoginPrompt = { [weak self] in self?.loginAlert?.dismiss(animated: false) }
        #endif
        NotificationCenter.default.addObserver(self, selector: #selector(backgrounded),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foregrounded),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    private func showLogin(reply: @escaping (String?, String?) -> Void) {
        guard var presenter = window?.rootViewController else { reply(nil, nil); return }
        while let next = presenter.presentedViewController { presenter = next }
        let alert = UIAlertController(title: "Camera Authentication",
            message: "Enter the camera's credentials for this viewing session. To save them, edit the camera in Settings.",
            preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Username" // never pre-filled from the saved address
            field.autocapitalizationType = .none; field.autocorrectionType = .no
            field.accessibilityIdentifier = "RtspCams.loginUsername"
        }
        alert.addTextField { field in
            field.placeholder = "Password"; field.isSecureTextEntry = true
            field.accessibilityIdentifier = "RtspCams.loginPassword"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in reply(nil, nil) })
        alert.addAction(UIAlertAction(title: "Connect", style: .default) { [weak alert] _ in
            guard let fields = alert?.textFields, let user = fields[0].text, !user.isEmpty,
                  let password = fields[1].text else { reply(nil, nil); return }
            reply(user, password)
        })
        loginAlert = alert
        presenter.present(alert, animated: true)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !appeared else { return }
        appeared = true
        switch source {
        case .grid: break
        case .camera(let camera):
            var transport = camera.transport
            // Diagnostics: try another transport without editing the saved camera.
            if let forced = TestHooks.forceTransport { transport = forced }
            startStream(camera.url, transport: transport, captureAudio: camera.captureAudio,
                        expectedSize: CameraPreviewStore.resolution(for: camera.id) ?? .zero,
                        metadata: CaptureMetadata(cameraName: camera.name, url: camera.url))
        case .testVideo(let url, let title):
            // Test sources are local files: name only, no address.
            let metadata = CaptureMetadata(cameraName: title, url: nil)
            startStream(url, captureAudio: !TestHooks.silentRecording, metadata: metadata)
        }
    }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func backgrounded() { playback.suspend() }
    @objc private func foregrounded() { playback.resume() }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let y = bounds.height-safeAreaInsets.bottom-54
        let barWidth: CGFloat = 216
        let portrait = bounds.height > bounds.width
        let top = max(safeAreaInsets.top, portrait ? 60 : 12) + 6
        let leading = max(safeAreaInsets.left, portrait ? 12 : 62) + 8
        closeButton.frame = CGRect(x: leading, y: top, width: 44, height: 44)
        audioButton.frame = CGRect(x: bounds.width - leading - 44, y: top, width: 44, height: 44)
        let titleWidth = max(0, min(220, bounds.width - 2 * (leading + 52)))
        titleLabel.frame = CGRect(x: bounds.midX - titleWidth/2, y: top+6, width: titleWidth, height: 32)
        bar.frame = CGRect(x:bounds.midX-barWidth/2,y:y,width:barWidth,height:46)
        photoButton.frame = CGRect(x: bar.frame.minX-66, y: y-5, width: 56, height: 56)
        recordButton.frame = CGRect(x: bar.frame.maxX+10, y: y-5, width: 56, height: 56)
        let mapSize = ViewportGeometry.navigator(scene: sceneSize)
        map.frame = CGRect(x: bounds.midX-mapSize.width/2, y: y-10-mapSize.height, width: mapSize.width, height: mapSize.height)
        preview.frame = map.bounds
        streamStatus.frame = CGRect(x:bounds.midX-144,y:map.frame.minY-26,width:288,height:22)
        let captureWidth = min(bounds.width-24, 344)
        let textHeight = captureStatus.sizeThatFits(CGSize(width: captureWidth - 16, height: .greatestFiniteMagnitude)).height
        let captureHeight = max(26, ceil(textHeight) + 8)
        captureStatus.frame = CGRect(x: bounds.midX-captureWidth/2, y: streamStatus.frame.minY-4-captureHeight, width: captureWidth, height: captureHeight)
        guard bounds.width > 0, bounds.height > 0,
              bounds.size != previous || sceneSize != laidOutScene || safeAreaInsets != laidOutInsets else { return }
        resizing = true
        let saved = focus
        let overview = previous != .zero && scroll.zoomScale <= scroll.minimumZoomScale+0.0001
        let ratio = previous == .zero ? 1 : scroll.zoomScale/fill
        previous = bounds.size
        laidOutInsets = safeAreaInsets
        scroll.frame = bounds
        if sceneSize != laidOutScene { applyScene() }
        let insets = safeAreaInsets
        let fitArea = ViewportGeometry.fitViewport(bounds.size, top: insets.top, left: insets.left,
                                                   bottom: insets.bottom, right: insets.right)
        fill = ViewportGeometry.scales(viewport: bounds.size, scene: sceneSize).fill
        scroll.maximumZoomScale = max(scroll.maximumZoomScale,fill*4)
        scroll.minimumZoomScale = min(fill, ViewportGeometry.scales(viewport: fitArea, scene: sceneSize).fit)
        scroll.maximumZoomScale = fill*4
        scroll.zoomScale = overview ? scroll.minimumZoomScale : ratio*fill
        scrollViewDidZoom(scroll)
        resizing = false
        seek(saved)
    }

    // Resize the logical scene at zoom 1 (identity transform); the caller restores
    // zoom and focus. Only geometry changes: the player is never touched.
    private func applyScene() {
        laidOutScene = sceneSize
        scroll.minimumZoomScale = min(scroll.minimumZoomScale, 1)
        scroll.maximumZoomScale = max(scroll.maximumZoomScale, 1)
        scroll.zoomScale = 1
        scene.frame = CGRect(origin: .zero, size: sceneSize)
        grid.frame = scene.bounds
        scroll.contentSize = sceneSize
        layoutVideo()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { scene }
    func scrollViewDidZoom(_ s: UIScrollView) {
        scene.center = CGPoint(x:max(bounds.width,s.contentSize.width)/2,
                               y:max(bounds.height,s.contentSize.height)/2)
        scrollViewDidScroll(s)
    }
    func scrollViewDidScroll(_ s: UIScrollView) {
        guard !resizing, scene.frame.width > 0 else { return }
        let r = s.bounds.intersection(scene.frame)
        guard !r.isNull else { return }
        let w = scene.frame.width, h = scene.frame.height
        focus = CGPoint(x:(r.midX-scene.frame.minX)/w,y:(r.midY-scene.frame.minY)/h)
        let mw = map.bounds.width, mh = map.bounds.height
        marker.frame = CGRect(x:(r.minX-scene.frame.minX)*mw/w,
                              y:(r.minY-scene.frame.minY)*mh/h,
                              width:r.width*mw/w,height:r.height*mh/h)
        let percent = { (x: CGFloat) in Int((100*x).rounded()) }
        map.accessibilityValue = "Center \(percent(focus.x))% horizontal, \(percent(focus.y))% vertical; visible \(percent(r.width/w))% width, \(percent(r.height/h))% height"
    }
    func seek(_ p: CGPoint) {
        scroll.contentOffset = ViewportGeometry.offset(focus: p, content: scene.frame.size,
                                                       viewport: bounds.size)
        scrollViewDidScroll(scroll)
    }
    private func updateCaptureControls() {
        let ready = streamHealthy && playback.canCapture
        let audible = playback.liveAudioEnabled && playback.canToggleLiveAudio
        audioButton.setImage(UIImage(systemName: audible ? "speaker.wave.2.fill" : "speaker.slash.fill"), for: .normal)
        audioButton.accessibilityLabel = !playback.canToggleLiveAudio ? "Live audio paused during capture" : (audible ? "Mute Live Audio" : "Play Live Audio")
        audioButton.isEnabled = streamHealthy && playback.canToggleLiveAudio
        // Only streams that carry audio get a speaker control.
        audioButton.isHidden = !live || bar.isHidden || !playback.hasAudio
        photoButton.isEnabled = ready
        recordButton.isEnabled = (ready || playback.isRecording) && !playback.recordingStopPending
        recordButton.recording = playback.isRecording
        recordButton.accessibilityLabel = playback.isRecording ? "Stop Recording" : "Record Video"
        photoButton.isHidden = !live || bar.isHidden
        recordButton.isHidden = !live || (bar.isHidden && !playback.isRecording)
    }

    @objc func toggle() {
        // VoiceOver users reach the controls by swiping, so never hide them.
        guard !UIAccessibility.isVoiceOverRunning || bar.isHidden else { return }
        bar.isHidden.toggle()
        map.isHidden = bar.isHidden
        closeButton.isHidden = bar.isHidden
        titleLabel.isHidden = bar.isHidden
        streamStatus.isHidden = !live || (bar.isHidden && streamHealthy)
        updateCaptureControls()
    }

    private func startStream(_ url: URL, transport: RTSPTransport = .automatic, captureAudio: Bool = true, expectedSize: CGSize = .zero,
                             metadata: CaptureMetadata? = nil) {
        live = true
        if case .camera(let camera) = source {
            playback.setKeyframeInterval(camera.keyframeInterval)
            playback.setCertificatePolicy(allowUntrusted: camera.allowUntrustedCertificate)
        }
        grid.isHidden = true
        video.isHidden = false
        // No stale grid masquerading as a video thumbnail.
        preview.image = nil
        map.layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
        map.layer.borderWidth = 1
        streamStatus.isHidden = false
        playback.start(url: url, transport: transport, captureAudio: captureAudio, expectedSize: expectedSize,
                       metadata: metadata, drawable: video) { [weak self] status in
            guard let self else { return }
            self.streamStatus.text = status
            self.streamHealthy = status.hasPrefix("Live ·") || status.hasPrefix("Test video ·")
            self.streamStatus.isHidden = self.bar.isHidden && self.streamHealthy
            if self.streamHealthy { self.updateSource(pixels: self.playback.videoSize, display: self.playback.displaySize) }
            self.schedulePreview()
            self.updateCaptureControls()
            #if DEBUG
            self.streamStatus.accessibilityValue = "Session \(self.playback.sessionNumber), displayed \(self.playback.displayedFrames)"
            #endif
        }
    }

    // Follows the camera's live size (also mid-stream changes) without restarting
    // the player: a new shape re-lays out the scene keeping zoom and focus; a new
    // resolution with the same shape only resizes the drawable.
    private func updateSource(pixels: CGSize, display: CGSize) {
        guard pixels.width > 0, pixels.height > 0, display.width > 0, display.height > 0 else { return }
        if !ViewportGeometry.sameShape(display, sceneSize) {
            sceneSize = ViewportGeometry.scene(for: display)
            sourcePixels = pixels
            // Lay out now: a deferred pass is not guaranteed inside the SwiftUI host.
            setNeedsLayout()
            layoutIfNeeded()
        } else if pixels != sourcePixels {
            sourcePixels = pixels
            layoutVideo()
        }
    }

    // Render at the camera's native pixel size so zoom shows native detail
    // (e.g. 7680×2160), within the measured OpenGL ES limit (frames above it
    // are scaled down for display by StreamPlayback).
    private func layoutVideo() {
        let limit = GPULimits.maxTextureSize
        let screenScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let pixels = sourcePixels == .zero ? sceneSize : sourcePixels
        let size = ViewportGeometry.drawable(pixels: pixels, scene: sceneSize, screenScale: screenScale, limit: limit)
        guard size.width > 0 else { return }
        let center = CGPoint(x: sceneSize.width / 2, y: sceneSize.height / 2)
        guard abs(video.bounds.width - size.width) > 0.5 || abs(video.bounds.height - size.height) > 0.5
                || video.center != center else { return }
        video.transform = .identity
        video.bounds = CGRect(origin: .zero, size: size)
        video.center = center
        video.transform = CGAffineTransform(scaleX: sceneSize.width / size.width, y: sceneSize.height / size.height)
    }

    // One list thumbnail per viewing session, shortly after live video starts.
    private func schedulePreview() {
        guard streamHealthy, !previewScheduled, case .camera(let camera) = source else { return }
        previewScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            guard self.streamHealthy, let file = CameraPreviewStore.writableImageURL(for: camera.id),
                  let size = self.playback.savePreview(to: file) else {
                self.previewScheduled = false // retried on the next healthy status
                return
            }
            CameraPreviewStore.saveResolution(size, display: self.playback.displaySize, for: camera.id)
        }
    }

    // VoiceOver panning by a third of the visible span, and zooming about the center.
    private func pan(dx: CGFloat, dy: CGFloat) {
        let w = scene.frame.width, h = scene.frame.height
        guard w > 0, h > 0 else { return }
        let visible = scroll.bounds.intersection(scene.frame)
        seek(CGPoint(x: min(1, max(0, focus.x + dx * visible.width / w / 3)),
                     y: min(1, max(0, focus.y + dy * visible.height / h / 3))))
    }
    private func zoomBy(_ factor: CGFloat) {
        let saved = focus
        scroll.zoomScale = min(scroll.maximumZoomScale, max(scroll.minimumZoomScale, scroll.zoomScale * factor))
        seek(saved)
    }

    @objc func moveMap(_ g: UIGestureRecognizer) {
        let p = g.location(in:map)
        if g is UIPanGestureRecognizer {
            if g.state == .began {
                mapGrab = marker.frame.contains(p)
                    ? CGPoint(x: p.x - marker.frame.midX, y: p.y - marker.frame.midY) : .zero
            }
            guard g.state == .began || g.state == .changed else { return }
        } else {
            mapGrab = .zero
        }
        seek(CGPoint(x: (p.x-mapGrab.x)/map.bounds.width,
                     y: (p.y-mapGrab.y)/map.bounds.height))
    }
    @objc func zoom(_ g: UITapGestureRecognizer) {
        let p = g.location(in:scene)
        guard scene.bounds.contains(p) else { return }
        let target = scroll.zoomScale > fill*1.01 ? fill : fill*2
        let tap = g.location(in:self)
        scroll.zoom(to: ViewportGeometry.zoomRect(anchor: p, screen: tap, viewport: bounds.size,
                                                  scene: sceneSize, scale: target),
                    animated: true)
    }
}

// Navigator map; VoiceOver adjusts it to pan horizontally.
final class NavigatorView: UIView {
    var onAdjust: ((Int) -> Void)?
    override var accessibilityTraits: UIAccessibilityTraits {
        get { super.accessibilityTraits.union(.adjustable) }
        set { super.accessibilityTraits = newValue }
    }
    override func accessibilityIncrement() { onAdjust?(1) }
    override func accessibilityDecrement() { onAdjust?(-1) }
}

// Camera-style capture control: a white ring around a white disc with a camera
// glyph (photo) or a red disc that morphs into a rounded square while recording.
final class CaptureButton: UIButton {
    enum Kind { case photo, video }
    private let ring = CAShapeLayer()
    private let core = CAShapeLayer()
    private let glyph = UIImageView()
    var recording = false {
        didSet { if recording != oldValue { updateCore(animated: true) } }
    }

    init(kind: Kind) {
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.35)
        ring.fillColor = nil
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 3
        core.fillColor = (kind == .photo ? UIColor.white : UIColor.systemRed).cgColor
        layer.addSublayer(ring)
        layer.addSublayer(core)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 6
        layer.shadowOffset = .zero
        if kind == .photo {
            glyph.image = UIImage(systemName: "camera.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
            glyph.tintColor = UIColor.black.withAlphaComponent(0.7)
            glyph.contentMode = .center
            glyph.isUserInteractionEnabled = false
            addSubview(glyph)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.width / 2
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        ring.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5)).cgPath
        glyph.frame = bounds
        updateCore(animated: false)
    }

    private func updateCore(animated: Bool) {
        let inset = recording ? bounds.width * 0.3 : 7
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: recording ? 5 : rect.width / 2).cgPath
        if animated, core.path != nil {
            let animation = CABasicAnimation(keyPath: "path")
            animation.fromValue = core.path
            animation.duration = 0.2
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            core.add(animation, forKey: "path")
        }
        core.path = path
    }

    override var isEnabled: Bool { didSet { alpha = isEnabled ? 1 : 0.45 } }
    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.12) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
            }
        }
    }
}
