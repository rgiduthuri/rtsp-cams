// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import UIKit
import OpenGLES
#if DEBUG
import OSLog
import Network
#endif
#if canImport(MobileVLCKit)
@preconcurrency import MobileVLCKit
#endif

// One drawable, one player per attempt, one timer. Only explicit connection
// management (never viewport gestures) starts or stops the player.
@MainActor final class StreamPlayback {
    static var available: Bool {
        #if canImport(MobileVLCKit)
        true
        #else
        false
        #endif
    }

    #if canImport(MobileVLCKit)
    private var player: VLCMediaPlayer?
    private let capture = StreamCapture()
    private var dialogProvider: VLCDialogProvider?
    private var dialogRenderer: CameraAuthRenderer?
    var requestLogin: ((String?, @escaping (String?, String?) -> Void) -> Void)?
    var cancelLoginPrompt: (() -> Void)?
    #endif
    private var timer: Timer?
    private var url: URL?
    // RTSPS: VLC plays the tunnel's local plain address (see RTSPSTunnel).
    private var tunnel: RTSPSTunnel?
    private var allowUntrustedCertificate = false
    private var transport: RTSPTransport = .automatic
    private var captureAudio = true
    private(set) var liveAudioEnabled = false
    // The stream carries an audio track (sticky for this viewing session).
    private(set) var hasAudio = false
    var canToggleLiveAudio: Bool { captureAudio || !captureBusy }
    private weak var drawable: UIView?
    private var update: ((String) -> Void)?
    private var suspended = false
    private var policy = ConnectionPolicy()
    private var started: TimeInterval = 0
    private var lastDisplayed = 0
    private var lastDemuxBytes = 0
    // Source size the current attempt scales down for display (frames larger
    // than the GPU texture limit). Recording copies the stream: native size.
    private var displayScaledSource: CGSize?
    private var scalingRestarted = false
    // live555's address for the next attempt, looked up off the main thread.
    private var routeAddress: UInt32?? = nil
    private var lookupGeneration = 0
    #if canImport(MobileVLCKit)
    private var largeFrameView: LargeFrameView?
    #endif
    #if DEBUG
    private let performanceLog = Logger(subsystem: "RtspCams", category: "PlaybackPerformance")
    private var lastSampleTime: TimeInterval = 0
    private var lastSampleFrames = 0
    private var firstFrameLogged = false
    private var lastLoggedState = -1
    private var codecLogged = false
    #endif
    private(set) var displayedFrames = 0
    private(set) var sessionNumber = 0

    var captureChanged: ((String) -> Void)? {
        didSet {
            #if canImport(MobileVLCKit)
            capture.onChange = { [weak self] message in
                self?.applyLiveAudio()
                self?.captureChanged?(message)
            }
            #endif
        }
    }
    var canCapture: Bool {
        #if canImport(MobileVLCKit)
        return capture.canCapture && player?.hasVideoOut == true && !previewBusy
        #else
        return false
        #endif
    }
    var captureBusy: Bool {
        #if canImport(MobileVLCKit)
        return capture.isBusy
        #else
        return false
        #endif
    }
    var isRecording: Bool {
        #if canImport(MobileVLCKit)
        return capture.isRecording
        #else
        return false
        #endif
    }
    var recordingStopPending: Bool {
        #if canImport(MobileVLCKit)
        return capture.stopPending
        #else
        return false
        #endif
    }
    // RTSPS cameras only: accept a certificate iOS can't verify. Set before start.
    func setCertificatePolicy(allowUntrusted: Bool) { allowUntrustedCertificate = allowUntrusted }

    // Camera's time between keyframes (nil: codec default), set before start.
    func setKeyframeInterval(_ interval: Double?) {
        #if canImport(MobileVLCKit)
        capture.keyframeInterval = interval
        #endif
    }

    // Camera's native frame size (also while the display is scaled down).
    var videoSize: CGSize {
        #if canImport(MobileVLCKit)
        guard let player else { return .zero }
        let shown = player.videoSize
        guard let source = displayScaledSource else { return shown }
        return shown.width > 0 ? source : .zero
        #else
        return .zero
        #endif
    }

    // Shape VLC draws: coded size corrected by the track's sample aspect ratio
    // (anamorphic encoders). Track info is read only when the coded size changes.
    private var codedForDisplay = CGSize.zero
    private var cachedDisplay = CGSize.zero
    var displaySize: CGSize {
        let coded = videoSize
        guard coded.width > 0, coded.height > 0 else { return .zero }
        if coded != codedForDisplay {
            cachedDisplay = coded
            #if canImport(MobileVLCKit)
            let tracks = player?.media?.tracksInformation as? [[String: Any]] ?? []
            let videos = tracks.filter { $0[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeVideo }
            let number = { (track: [String: Any], key: String) in CGFloat((track[key] as? NSNumber)?.doubleValue ?? 0) }
            if let track = videos.first(where: { number($0, VLCMediaTracksInformationVideoWidth) == coded.width }) ?? videos.first {
                codedForDisplay = coded // cache once track info is available
                cachedDisplay = ViewportGeometry.display(coded: coded,
                    sampleAspect: number(track, VLCMediaTracksInformationSourceAspectRatio),
                    number(track, VLCMediaTracksInformationSourceAspectRatioDenominator))
            }
            #endif
        }
        return cachedDisplay
    }

    func takePhoto() {
        #if canImport(MobileVLCKit)
        if afterPreview({ [weak self] in self?.takePhoto() }) { return }
        if let player { capture.snapshot(player) }
        #endif
    }

    func toggleRecording() {
        #if canImport(MobileVLCKit)
        if capture.isRecording { capture.requestStop() }
        else if afterPreview({ [weak self] in self?.toggleRecording() }) { return }
        else if let player { capture.record(player, includeAudio: captureAudio) }
        #endif
    }

    // A list thumbnail may be in flight; VLC reports it through the same
    // callback as a capture, so start the capture once it is done.
    private func afterPreview(_ action: @escaping @MainActor () -> Void) -> Bool {
        guard previewBusy else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { action() } }
        return true
    }

    // Small list thumbnail of the live picture. It is in flight until VLC has
    // written its file (large frames can take seconds), plus a moment for
    // VLC's callback; 10 s caps a lost snapshot.
    private var previewFile: URL?
    private var previewRequested = Date.distantPast
    private var previewStarted: TimeInterval = 0
    private var previewWritten: TimeInterval?
    private var previewBusy: Bool {
        guard let file = previewFile else { return false }
        if previewWritten == nil,
           let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
           modified >= previewRequested { previewWritten = now }
        let done = previewWritten.map { now - $0 > 0.5 } ?? (now - previewStarted > 10)
        if done { previewFile = nil }
        return !done
    }
    func savePreview(to file: URL) -> CGSize? {
        #if canImport(MobileVLCKit)
        guard let player, player.hasVideoOut, !capture.isBusy else { return nil }
        let size = videoSize
        guard size.width > 0, size.height > 0 else { return nil }
        previewFile = file; previewRequested = Date(); previewStarted = now; previewWritten = nil
        player.saveVideoSnapshot(at: file.path, withWidth: 640, andHeight: 0)
        return size
        #else
        return nil
        #endif
    }

    func toggleLiveAudio() {
        guard canToggleLiveAudio else { return }
        liveAudioEnabled.toggle()
        applyLiveAudio()
    }

    private func applyLiveAudio() {
        #if canImport(MobileVLCKit)
        let muted = !liveAudioEnabled || (!captureAudio && captureBusy)
        player?.audio?.isMuted = muted
        #endif
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start(url: URL, transport: RTSPTransport = .automatic, captureAudio: Bool = true, expectedSize: CGSize = .zero,
               metadata: CaptureMetadata? = nil, drawable: UIView, update: @escaping (String) -> Void) {
        stop()
        capture.metadata = metadata
        // A known oversized camera is scaled for display from the first frame.
        displayScaledSource = GPULimits.exceeds(expectedSize) ? expectedSize : nil
        scalingRestarted = false
        routeAddress = nil
        self.url = url
        self.transport = transport
        self.captureAudio = captureAudio
        liveAudioEnabled = false
        hasAudio = false
        self.drawable = drawable
        self.update = update
        policy = ConnectionPolicy()
        if StreamAddress.isSecure(url) { startTunnel(url); return }
        beginAttempt()
    }

    private func startTunnel(_ camera: URL) {
        guard let tunnel = RTSPSTunnel(camera: camera, allowUntrusted: allowUntrustedCertificate) else {
            finish(StreamAddress.invalidAddress); return
        }
        self.tunnel = tunnel
        transport = .tcp // RTP stays inside the TLS connection
        url = nil
        update?("Connecting…")
        // A rejected certificate is not retried: it needs the user's decision.
        tunnel.onCertificateFailure = { [weak self, weak tunnel] message in
            guard let self, let tunnel, self.tunnel === tunnel else { return }
            self.finish(message)
        }
        tunnel.start { [weak self, weak tunnel] port in
            guard let self, let tunnel, self.tunnel === tunnel else { return }
            guard let port, let local = StreamAddress.tunneled(camera, port: port) else {
                self.finish("Couldn't start the secure connection"); return
            }
            self.url = local
            self.beginAttempt()
        }
    }

    private func beginAttempt() {
        guard !suspended, let url, let drawable else { return }
        releasePlayer()
        #if canImport(MobileVLCKit)
        // A libVLC stop that never returned keeps its threads and buffers (66 MB+
        // at 8K): don't pile up more players behind it.
        if VLCTeardown.hasStuckPlayer {
            finish("Camera not responding · close the viewer and try again later"); return
        }
        // live555 needs this device's address toward the camera (see
        // Live555Address). Resolving a host name can take seconds: off the main thread.
        if !url.isFileURL, routeAddress == nil {
            let host = url.host ?? ""
            if StreamAddress.isIPLiteral(host) {
                routeAddress = .some(Live555Address.localAddress(toward: host))
            } else {
                lookupGeneration += 1
                let generation = lookupGeneration
                update?(policy.retries == 0 ? "Connecting…" : "Reconnecting · attempt \(policy.retries)")
                DispatchQueue.global(qos: .userInitiated).async {
                    let address = Live555Address.localAddress(toward: host)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { [weak self] in
                            guard let self, self.lookupGeneration == generation, self.url == url, self.player == nil else { return }
                            self.routeAddress = .some(address)
                            self.beginAttempt()
                        }
                    }
                }
                return
            }
        }
        if capture.holdsPlayer {
            let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.beginAttempt() } }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        // Avoid verbose diagnostic output: the URL may contain credentials.
        var options = ["--quiet"]
        #if targetEnvironment(simulator)
        options += ["--avcodec-hw=none", "--avcodec-threads=2"]
        #endif
        // Before each connection: live555's own-address lookup stalls on iOS.
        if !url.isFileURL, let address = routeAddress {
            Live555Address.set(address)
            #if DEBUG
            diagnostic("live555 address: \(address != nil ? "set from route" : "not set")")
            #endif
        }
        routeAddress = nil // looked up again for each attempt (the network may change)
        let player = VLCMediaPlayer(options: options)
        let renderer = CameraAuthRenderer()
        let provider = VLCDialogProvider(library: player.libraryInstance, customUI: true)
        renderer.provider = provider
        renderer.onLogin = { [weak self, weak renderer] username, reply in
            guard let self, let renderer, self.dialogRenderer === renderer,
                  let request = self.requestLogin else { reply(nil, nil); return }
            request(username) { [weak self, weak renderer] user, password in
                guard let self, let renderer, self.dialogRenderer === renderer else { return }
                reply(user, password)
                if let user, let password {
                    // Session-only credentials survive reconnect in memory.
                    // Persist only when the user explicitly edits Settings.
                    if let url = self.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                        StreamAddress.setCredentials(&parts, user: user, password: password)
                        self.url = parts.url
                    }
                    self.started = self.now
                    self.policy.beginAttempt(at: self.now)
                } else { self.finish("Authentication cancelled · reopen camera") }
            }
        }
        renderer.onCancel = { [weak self] in self?.cancelLoginPrompt?() }
        provider?.customRenderer = renderer
        self.dialogProvider = provider
        self.dialogRenderer = renderer
        let media = VLCMedia(url: url)
        if url.isFileURL {
            media.addOption(":input-repeat=65535")
        } else {
            // Retries get more jitter headroom for bursty high-resolution keyframes.
            media.addOption(":network-caching=\(policy.retries == 0 ? 300 : 1000)")
            // live555's default 250 KB frame buffer truncates large 4K/8K keyframes.
            media.addOption(":rtsp-frame-buffer-size=4000000")
            // Recordings: skip MP4 "faststart", which rewrites the whole file on stop.
            media.addOption(":no-sout-mp4-faststart")
            // Automatic: TCP first; alternate retries use libVLC's UDP-first mode
            // (with its own TCP fallback) for servers that reject interleaved TCP (461).
            let udpRetry = transport == .automatic && policy.retries % 2 == 1
            if !udpRetry, let option = transport.vlcOption { media.addOption(option) }
        }
        // A previous player whose libVLC stop never returned keeps its view.
        for case let stale as LargeFrameView in drawable.subviews { stale.removeFromSuperview() }
        if let source = displayScaledSource {
            largeFrameView = LargeFrameView.attach(to: player, size: GPULimits.fitted(source), in: drawable)
        }
        if largeFrameView == nil { player.drawable = drawable } // VLC's own OpenGL ES output
        #if DEBUG
        if !url.isFileURL, let host = url.host, !host.isEmpty, let port = StreamAddress.port(of: url) {
            NetworkProbe.check(host: host, port: port) { [weak self] result in self?.diagnostic(result) }
        }
        diagnostic("Attempt \(policy.retries + 1): \(url.isFileURL ? "file" : url.scheme ?? "?"), \(largeFrameView == nil ? "VLC output" : "large-frame view"), GPU limit \(Int(GPULimits.maxTextureSize))")
        #endif
        player.media = media
        self.player = player
        started = now
        policy.beginAttempt(at: started)
        sessionNumber += 1
        lastDisplayed = 0
        lastDemuxBytes = 0
        displayedFrames = 0
        #if DEBUG
        firstFrameLogged = false
        lastLoggedState = -1
        codecLogged = false
        lastSampleTime = started
        lastSampleFrames = 0
        #endif
        update?(policy.retries == 0 ? "Connecting…" : "Reconnecting · attempt \(policy.retries)")
        applyLiveAudio()
        player.play()
        applyLiveAudio()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        #else
        finish("MobileVLCKit not installed")
        #endif
    }

    #if canImport(MobileVLCKit)
    private func poll() {
        guard let player, let url else { return }
        applyLiveAudio()
        if dialogRenderer?.waitingForLogin == true { return }
        let rawFrames = Int(player.media?.statistics.displayedPictures ?? 0)
        if rawFrames >= 0 {
            displayedFrames += rawFrames >= lastDisplayed ? rawFrames - lastDisplayed : rawFrames
            lastDisplayed = rawFrames
        }
        if !hasAudio, let tracks = player.audioTrackIndexes as? [NSNumber], tracks.contains(where: { $0.intValue >= 0 }) {
            hasAudio = true
        }
        let size = videoSize
        let hasSize = player.hasVideoOut && size.width > 0 && size.height > 0
        if hasSize { capture.checkResolution(size) }
        // The video track's size is known before VLC creates its output, which
        // never happens for frames its OpenGL ES output can't show (8K on iPhone).
        let shown = hasSize ? size : Self.trackSize(player)
        if let shown, !scalingRestarted, let source = displayScalingChange(player, shown: shown) {
            // One restart per start() to add, update or remove display scaling
            // (never a loop, e.g. with stale track info). Not a retry.
            scalingRestarted = true
            displayScaledSource = source
            #if DEBUG
            diagnostic("Display scaling: \(source.map { "\(Int($0.width))x\(Int($0.height))" } ?? "off"), GPU limit \(Int(GPULimits.maxTextureSize))")
            #endif
            restartAfterTeardown()
            return
        }
        #if DEBUG
        // Numeric diagnostics only; no camera names, addresses or credentials.
        logConnection(player, size: size)
        if hasSize && displayedFrames > 0 {
            if !firstFrameLogged {
                firstFrameLogged = true
                let startup = Int((now - started) * 1000)
                diagnostic("First frame: \(startup) ms, \(Int(size.width))x\(Int(size.height)), \(self.largeFrameView == nil ? "VLC output" : "large-frame view"), GPU limit \(Int(GPULimits.maxTextureSize))")
            }
            let elapsed = now - lastSampleTime
            if elapsed >= 5 {
                let fps = Double(displayedFrames - lastSampleFrames) / elapsed
                let losses = player.media?.statistics.lostPictures ?? 0
                let thermal = ProcessInfo.processInfo.thermalState.rawValue
                diagnostic("Displayed fps: \(fps), VLC lost frames total: \(losses), thermal: \(thermal), recording: \(self.isRecording)")
                lastSampleTime = now
                lastSampleFrames = displayedFrames
            }
        }
        #endif
        // On a repeating file, transient Ended/Stopped can be normal.
        let terminal = player.state == .error || (!url.isFileURL && now - started > 2 &&
                       (player.state == .ended || player.state == .stopped))
        let demuxBytes = Int(player.media?.statistics.demuxReadBytes ?? 0)
        let receiving = demuxBytes > lastDemuxBytes
        lastDemuxBytes = max(lastDemuxBytes, demuxBytes)
        let observation = policy.observe(at: now, displayed: hasSize ? displayedFrames : 0,
                                         terminal: terminal, receiving: receiving)
        switch observation {
        case .connecting: break
        case .live:
            guard hasSize else { update?("Waiting for video…"); return }
            update?("\(url.isFileURL ? "Test video" : "Live") · \(Int(size.width)) × \(Int(size.height))")
        case .buffering:
            update?("Waiting for video…")
        case .retry:
            #if DEBUG
            let reason = terminal ? "VLC ended/error" : (displayedFrames > 0 ? "frames stalled" : "no frames before startup timeout")
            diagnostic("Retry: \(reason)")
            #endif
            retryOrFinish()
        }
    }
    #endif

    #if canImport(MobileVLCKit)
    // Returns the new scaled source (.some(nil) = no scaling) when the stream's
    // native size no longer matches the current display scaling.
    private static func trackSize(_ player: VLCMediaPlayer) -> CGSize? {
        let tracks = player.media?.tracksInformation as? [[String: Any]] ?? []
        guard let track = tracks.first(where: { $0[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeVideo }),
              let w = (track[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.doubleValue,
              let h = (track[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    private func displayScalingChange(_ player: VLCMediaPlayer, shown: CGSize) -> CGSize?? {
        guard let scaled = displayScaledSource else {
            return GPULimits.exceeds(shown) ? .some(shown) : nil
        }
        // Scaled: the track reports the native size. Ignore small differences
        // (coded vs visible size alignment).
        guard let native = Self.trackSize(player) else { return nil }
        guard abs(native.width / scaled.width - 1) > 0.02 || abs(native.height / scaled.height - 1) > 0.02 else { return nil }
        return .some(GPULimits.exceeds(native) ? native : nil)
    }
    #endif

    #if DEBUG
    // Numeric diagnostics only (never addresses or credentials), also kept in
    // a file so a run on an iPhone can be inspected without a device log.
    private func diagnostic(_ message: String) {
        performanceLog.info("\(message, privacy: .public)")
        DiagnosticsFile.append(message)
    }
    #endif

    #if DEBUG && canImport(MobileVLCKit)
    // Separates network/auth (no bytes), demux and decoder problems (bytes
    // but no decoded/displayed video). Codec is a fourcc, never stream metadata.
    private func logConnection(_ player: VLCMediaPlayer, size: CGSize) {
        let state = Int(player.state.rawValue)
        if state != lastLoggedState {
            lastLoggedState = state
            let names = ["stopped", "opening", "buffering", "ended", "error", "playing", "paused", "esAdded"]
            let name = state < names.count ? names[state] : String(state)
            diagnostic("VLC state: \(name) at \(Int((self.now - self.started) * 1000)) ms")
        }
        if !codecLogged, let tracks = player.media?.tracksInformation as? [[String: Any]],
           let video = tracks.first(where: { $0[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeVideo }),
           let fourcc = (video[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value {
            codecLogged = true
            let code = String(bytes: (0..<4).map { UInt8(truncatingIfNeeded: fourcc >> ($0 * 8)) }, encoding: .ascii) ?? "?"
            let w = (video[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.intValue ?? 0
            let h = (video[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.intValue ?? 0
            diagnostic("Video track: \(code) \(w)x\(h)")
        }
        guard displayedFrames == 0, now - lastSampleTime >= 2, let stats = player.media?.statistics else { return }
        lastSampleTime = now
        diagnostic("Waiting: read \(stats.readBytes) B, demux \(stats.demuxReadBytes) B, corrupted \(stats.demuxCorrupted), decoded video \(stats.decodedVideo), displayed \(stats.displayedPictures), size \(Int(size.width))x\(Int(size.height))")
    }
    #endif

    private func retryOrFinish() {
        releasePlayer()
        guard let url, !url.isFileURL else {
            finish("No video · reopen to retry")
            return
        }
        // Keeps trying while the viewer is open; closing it stops the player.
        // Counts down to the next attempt once per second.
        let deadline = now + policy.nextRetry()
        let attempt = policy.retries
        let show: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.update?("Retry \(attempt) in \(max(1, Int((deadline - self.now).rounded(.up))))s")
        }
        show()
        // Timers run on the main run loop.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard self.now >= deadline - 0.05 else { show(); return }
                self.timer?.invalidate()
                self.timer = nil
                self.beginAttempt()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func suspend() {
        guard url != nil, !suspended else { return }
        suspended = true
        releasePlayer()
        update?("Paused in background")
    }

    func resume() {
        guard suspended, url != nil else { return }
        suspended = false
        policy = ConnectionPolicy()
        beginAttempt()
    }

    // `then` runs on the main thread once the previous player has stopped.
    private func releasePlayer(then: (@MainActor @Sendable () -> Void)? = nil) {
        timer?.invalidate()
        timer = nil
        #if canImport(MobileVLCKit)
        let oldPlayer = player
        let oldProvider = dialogProvider
        let oldRenderer = dialogRenderer
        dialogProvider = nil
        dialogRenderer = nil
        oldRenderer?.cancel()
        player = nil
        let oldFrameView = largeFrameView
        largeFrameView = nil
        if let oldPlayer {
            capture.interrupt {
                // libVLC's stop and release wait for its network and decoder
                // threads (seconds on an unresponsive camera; VLCMediaPlayer.stop()
                // itself returns early): never on the main thread. The serial queue
                // also orders each TEARDOWN before a restart queued after it.
                VLCTeardown.retire(oldPlayer) {
                    // UIKit objects are released on the main thread once the
                    // player has stopped (it keeps the large-frame view alive).
                    _ = oldProvider
                    _ = oldRenderer
                    oldFrameView?.removeFromSuperview()
                    then?()
                }
            }
        } else {
            oldFrameView?.removeFromSuperview()
            then?()
        }
        #endif
    }


    // Restart only after the previous player has stopped (single-session cameras).
    private func restartAfterTeardown() {
        let expected = sessionNumber // ignore if the viewer stopped or restarted meanwhile
        let restart: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.player == nil, self.sessionNumber == expected else { return }
            self.beginAttempt()
        }
        releasePlayer(then: restart)
        // A libVLC stop that never returns must not leave the viewer idle: the
        // restart then reports the camera as not responding (see VLCTeardown).
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { MainActor.assumeIsolated { restart() } }
    }

    private func finish(_ status: String) {
        let callback = update
        stop()
        callback?(status)
    }

    func stop() {
        lookupGeneration += 1 // a pending address lookup is ignored
        routeAddress = nil
        releasePlayer()
        tunnel?.stop()
        tunnel = nil
        url = nil
        drawable = nil
        update = nil
        suspended = false
    }

    // The viewer releases its playback on the main thread.
    deinit { MainActor.assumeIsolated { stop() } }
}

#if canImport(MobileVLCKit)
/// Never display raw VLC strings; they may include a credential-bearing URL.
@MainActor private final class CameraAuthRenderer: NSObject, VLCCustomDialogRendererProtocol {
    weak var provider: VLCDialogProvider?
    private var reference: NSValue?
    var waitingForLogin: Bool { reference != nil }
    var onLogin: ((String?, @escaping (String?, String?) -> Void) -> Void)?
    var onCancel: (() -> Void)?

    nonisolated func showLogin(withTitle title: String, message: String, defaultUsername username: String?,
                               askingForStorage: Bool, withReference reference: NSValue) {
        nonisolated(unsafe) let reference = reference // an opaque handle, used on the main thread only
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.reference != nil { self.provider?.dismissDialog(withReference: reference); return }
            self.reference = reference
            guard let onLogin = self.onLogin else { self.cancel(); return }
            onLogin(username) { [weak self] user, password in
                guard let self, self.reference == reference else { return }
                self.reference = nil
                if let user, let password {
                    self.provider?.postUsername(user, andPassword: password, forDialogReference: reference, store: false)
                } else { self.provider?.dismissDialog(withReference: reference) }
            }
        }
    }
    func cancel() {
        guard let reference else { return }
        self.reference = nil
        provider?.dismissDialog(withReference: reference)
        onCancel?()
    }
    nonisolated func showError(withTitle error: String, message: String) {}
    nonisolated func showQuestion(withTitle title: String, message: String, type: VLCDialogQuestionType,
                                  cancel: String?, action1String: String?, action2String: String?, withReference reference: NSValue) {
        nonisolated(unsafe) let reference = reference
        DispatchQueue.main.async { [weak self] in self?.provider?.dismissDialog(withReference: reference) }
    }
    nonisolated func showProgress(withTitle title: String, message: String, isIndeterminate: Bool, position: Float,
                      cancel: String?, withReference reference: NSValue) {}
    nonisolated func updateProgress(withReference reference: NSValue, message: String?, position: Float) {}
    nonisolated func cancelDialog(withReference reference: NSValue) {
        nonisolated(unsafe) let reference = reference
        DispatchQueue.main.async { [weak self] in
            guard let self, self.reference == reference else { return }
            self.reference = nil
            // libVLC requires a dismiss after its own cancel to free the dialog.
            self.provider?.dismissDialog(withReference: reference)
            self.onCancel?()
        }
    }
}
#endif

// VLC's video output uses OpenGL ES; its texture and render-buffer limit is
// measured once on this device (simulator software renderer: 4096).
enum GPULimits {
    static let maxTextureSize: CGFloat = {
        let probe: MaxTextureProbe.Type = OpenGLESProbe.self
        let size = probe.maxSize()
        return size > 0 ? CGFloat(size) : 4096
    }()

    // MobileVLCKit's OpenGL ES output can show nothing for frames well within
    // the reported limit (iPhone 16 Pro: 16384 reported, 7680×2160 decoded but
    // never displayed; 3840 shown). Wider frames use LargeFrameView, sized by
    // `fitted` (native where the GPU allows it).
    static let vlcOutputLimit: CGFloat = min(maxTextureSize, 3840)

    static func exceeds(_ size: CGSize) -> Bool { max(size.width, size.height) > vlcOutputLimit }

    // Same shape inside the limit; width a multiple of 16 (64-byte BGRA rows), even height.
    static func fitted(_ size: CGSize) -> CGSize {
        let k = min(1, maxTextureSize / max(size.width, size.height, 1))
        let step = { (v: CGFloat, n: CGFloat) in max(n, (v * k / n).rounded(.down) * n) }
        return CGSize(width: step(size.width, 16), height: step(size.height, 2))
    }
}

// Called through a protocol so the deprecated OpenGL ES query stays contained.
private protocol MaxTextureProbe { static func maxSize() -> Int }
private enum OpenGLESProbe: MaxTextureProbe {
    @available(iOS, deprecated: 12.0, message: "Matches MobileVLCKit's OpenGL ES video output")
    static func maxSize() -> Int {
        guard let context = EAGLContext(api: .openGLES3) ?? EAGLContext(api: .openGLES2) else { return 0 }
        let previous = EAGLContext.current()
        EAGLContext.setCurrent(context)
        defer { EAGLContext.setCurrent(previous) }
        var texture: GLint = 0
        var renderbuffer: GLint = 0
        glGetIntegerv(GLenum(GL_MAX_TEXTURE_SIZE), &texture)
        glGetIntegerv(GLenum(GL_MAX_RENDERBUFFER_SIZE), &renderbuffer)
        return Int(min(texture, renderbuffer))
    }
}

#if canImport(MobileVLCKit)
// libVLC's stop and final release both block until its threads end, and those
// threads may wait for the main thread: neither may run on the main thread.
// Blocks queued to the main thread while libVLC stops (MobileVLCKit events)
// hold the player too, so its last reference must be dropped only after
// libVLC has really stopped and those blocks have run. Otherwise the main
// thread can end up in libVLC's destroy, waiting forever when a stop hangs
// (seen after an hour-long session: input thread stuck in input_DecoderWait).
enum VLCTeardown {
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Void
    // libvlc_media_player_stop returns once the input thread has ended;
    // VLCMediaPlayer.stop() returns before that.
    private static let stopAndWait: Stop? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "libvlc_media_player_stop")
        .map { unsafeBitCast($0, to: Stop.self) } // RTLD_DEFAULT
    // Only the box owns the player, and it is emptied off the main thread.
    private final class Box: @unchecked Sendable { var player: VLCMediaPlayer?; init(_ p: VLCMediaPlayer) { player = p } }
    // Each player stops on its own worker: a libVLC stop that never returns
    // keeps only that player (and its view) and blocks nothing else.
    // Stops still running, by start time (main thread only).
    @MainActor private static var running: [UUID: TimeInterval] = [:]
    /// A stop has been running for over 10 s (libVLC wedged on a camera).
    @MainActor static var hasStuckPlayer: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return running.values.contains { now - $0 > 10 }
    }

    @MainActor static func retire(_ player: VLCMediaPlayer, afterwards: (@MainActor @Sendable () -> Void)? = nil) {
        player.delegate = nil
        let box = Box(player)
        let id = UUID()
        running[id] = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos: .utility).async {
            if let player = box.player {
                if let stopAndWait, let handle = LibVLCVideo.handle(of: player) { stopAndWait(handle) } else { player.stop() }
            }
            DispatchQueue.main.async { // after the blocks libVLC queued while stopping
                MainActor.assumeIsolated { running[id] = nil; afterwards?() }
                DispatchQueue.global(qos: .utility).async { box.player = nil }
            }
        }
    }
}
#endif

#if DEBUG

// Debug only: a plain TCP connection to the camera's port, to separate network
// or permission problems (iOS reports Local Network denial as a path reason)
// from RTSP problems. Logs timings and reasons only, never the address.
enum NetworkProbe {
    static func check(host: String, port: Int, report: @escaping @MainActor @Sendable (String) -> Void) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let start = Date()
        let queue = DispatchQueue(label: "RtspCams.networkProbe")
        let elapsed: @Sendable () -> Int = { Int(Date().timeIntervalSince(start) * 1000) }
        let done = Once()
        let finish: @Sendable (String) -> Void = { message in
            guard done.claim() else { return }
            connection.cancel()
            DispatchQueue.main.async { MainActor.assumeIsolated { report("TCP probe: \(message)") } }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: finish("connected in \(elapsed()) ms")
            case .failed(let error): finish("failed after \(elapsed()) ms: \(error)")
            case .waiting(let error):
                let reason = connection.currentPath.map { "\($0.unsatisfiedReason)" } ?? "?"
                finish("waiting after \(elapsed()) ms: \(error), path reason \(reason)")
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { finish("no answer in 10 s") }
    }

    // Used on the probe's serial queue only.
    private final class Once: @unchecked Sendable {
        private var claimed = false
        func claim() -> Bool { defer { claimed = true }; return !claimed }
    }
}
#endif

// live555 (VLC's RTSP client) finds the device's own IPv4 address with a
// multicast self-test, which iOS blocks without the multicast entitlement: each
// lookup then waits about 10 s, before the camera is even contacted (measured on
// iPhone 16 Pro; the simulator allows multicast). With ReceivingInterfaceAddr
// set, live555 uses that address instead (and binds its sockets to it), so it
// is set before every attempt to the local address of the route toward the
// camera, or reset to "any" (live555's default) when there is none.
enum Live555Address {
    // Written on the main thread before each player is created.
    nonisolated(unsafe) private static let variable = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ReceivingInterfaceAddr")?
        .assumingMemoryBound(to: UInt32.self)

    // Called on the main thread just before a player is created. One live player
    // at a time (a stuck one is never joined by another), so the value an RTSP
    // session reads during setup is its own.
    @MainActor static func set(_ address: UInt32?) {
        variable?.pointee = address ?? 0 // INADDR_ANY: live555's default
    }

    // Local address of the route toward `host` (a connected UDP socket sends
    // nothing). May block on a name lookup: call off the main thread for names.
    nonisolated static func localAddress(toward host: String) -> UInt32? {
        guard !host.isEmpty else { return nil }
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "554", &hints, &info) == 0, let first = info else { return nil }
        defer { freeaddrinfo(info) }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen) == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0, local.sin_addr.s_addr != 0 else { return nil }
        return local.sin_addr.s_addr
    }
}
