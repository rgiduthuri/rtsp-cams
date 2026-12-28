// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import UIKit
import Photos
import AVFoundation
import ImageIO
#if DEBUG
import OSLog
#endif
#if canImport(MobileVLCKit)
@preconcurrency import MobileVLCKit
#endif

// Only add permission is requested, when the user first captures something.
@MainActor enum CaptureLibrary {
    static let pendingChanged = Notification.Name("RtspCamsPendingCapturesChanged")
    // All capture/export entry points run on the main queue. Hide active
    // imports from retry and discard to avoid duplicated Photos assets.
    private static var inFlight: Set<URL> = []
    #if DEBUG
    // Step results only (error domain/code); never file names or paths.
    nonisolated static let log = Logger(subsystem: "RtspCams", category: "PlaybackPerformance")
    #endif
    private static func notifyPending() { NotificationCenter.default.post(name: pendingChanged, object: nil) }
    static func authorize(_ completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { result in
                DispatchQueue.main.async { completion(result == .authorized || result == .limited) }
            }
        } else {
            completion(status == .authorized || status == .limited)
        }
    }

    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(TestHooks.isolated("PendingCaptures"), isDirectory: true)
    }

    // Temporary capture work (VLC output folders, rewrap/repack copies).
    nonisolated static var workFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("CaptureWork", isDirectory: true) }
    nonisolated static func workFile(_ ext: String) -> URL {
        try? FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        return workFolder.appendingPathComponent(UUID().uuidString + "." + ext)
    }
    // Bytes available for user-initiated work; nil if unknown.
    nonisolated static var freeSpace: Int64? {
        try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
    nonisolated static func cleanWorkFolder() { try? FileManager.default.removeItem(at: workFolder) }

    static var pendingFiles: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles])) ?? []).filter { !inFlight.contains($0) }
    }

    // Embeds the camera information in a staged (pending) capture: TIFF
    // Make/Model for photos, QuickTime metadata for MP4/MOV videos, via a
    // lossless copy. The original stays pending until the copy is verified and
    // has replaced it; otherwise (e.g. AVI/MKV, failure) it is kept untagged.
    static func embed(_ metadata: CaptureMetadata, in staged: URL, video: Bool) async -> URL {
        guard inFlight.insert(staged).inserted else { return staged }
        notifyPending()
        defer { inFlight.remove(staged); notifyPending() }
        guard let tagged = video ? await taggedVideo(staged, metadata) : taggedPhoto(staged, metadata) else { return staged }
        let destination = staged.deletingPathExtension().appendingPathExtension(tagged.pathExtension)
        do {
            if destination == staged {
                _ = try FileManager.default.replaceItemAt(staged, withItemAt: tagged)
            } else {
                try FileManager.default.moveItem(at: tagged, to: destination)
                try? FileManager.default.removeItem(at: staged)
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: tagged)
            return staged
        }
    }

    private static func taggedVideo(_ file: URL, _ metadata: CaptureMetadata) async -> URL? {
        guard ["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased()),
              let tagged = await HEVCRewrap.remux(file, metadata: metadata.videoItems) else { return nil }
        // Same picture size and length as the original, or keep the original.
        // Picture size and video frame count (VLC's HEVC tracks start with an
        // empty edit, so track durations differ for an identical copy).
        func summary(_ url: URL) async -> (CGSize, Int64)? {
            guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
                  let size = try? await track.load(.naturalSize),
                  (try? await track.load(.canProvideSampleCursors)) == true,
                  let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return nil }
            return (size, cursor.stepInDecodeOrder(byCount: Int64.max) + 1)
        }
        guard let original = await summary(file), let copy = await summary(tagged),
              original.0 == copy.0, original.1 == copy.1 else {
            try? FileManager.default.removeItem(at: tagged)
            return nil
        }
        return tagged
    }

    private static func taggedPhoto(_ file: URL, _ metadata: CaptureMetadata) -> URL? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let type = CGImageSourceGetType(source) else { return nil }
        let tagged = workFile(file.pathExtension.isEmpty ? "png" : file.pathExtension)
        guard let destination = CGImageDestinationCreateWithURL(tagged as CFURL, type, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0, metadata.imageProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: tagged)
            return nil
        }
        return tagged
    }

    // Media left by a failed capture (stop error, timeout, staging failure):
    // keep anything non-trivial in Pending Captures instead of the wiped
    // work folder. Returns how many files were kept.
    static func salvage(_ folder: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var kept = 0
        for file in files where ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 4096 {
            if (try? stage(file, video: file.pathExtension.lowercased() != "png")) != nil { kept += 1 }
        }
        if kept > 0 { notifyPending() }
        return kept
    }

    // Completed files are renamed before saving. VLC may use stream metadata
    // in its generated filename; never display or log that filename.
    static func stage(_ source: URL, video: Bool) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var metadata = URLResourceValues()
        metadata.isExcludedFromBackup = true
        try folder.setResourceValues(metadata)
        let ext = video ? source.pathExtension.lowercased() : "png"
        let destination = directory.appendingPathComponent("RTSP-\(UUID().uuidString).\(ext.isEmpty ? "mp4" : ext)")
        try FileManager.default.moveItem(at: source, to: destination)
        protect(destination)
        return destination
    }

    // Captures are encrypted while the device is locked, except a file already
    // open (a recording finishing in the background).
    private static func protect(_ file: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: file.path)
    }

    // Visible in Files › On My iPhone › RTSP Cams and in Finder (UIFileSharingEnabled).
    static var recordingsFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Recordings", isDirectory: true)
    }

    // Moves a staged pending capture into the shared Recordings folder as
    // "<camera> <date>.<ext>". On failure it stays pending (retry/export).
    static func saveToFiles(_ staged: URL, cameraName: String?) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let camera = (cameraName ?? "Camera").components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        let base = "\(camera) \(formatter.string(from: captureDate(staged) ?? Date()))"
        do {
            try FileManager.default.createDirectory(at: recordingsFolder, withIntermediateDirectories: true)
            var target = recordingsFolder.appendingPathComponent(base).appendingPathExtension(staged.pathExtension)
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = recordingsFolder.appendingPathComponent("\(base) \(n)").appendingPathExtension(staged.pathExtension); n += 1
            }
            try FileManager.default.moveItem(at: staged, to: target)
            protect(target)
            notifyPending()
            return true
        } catch { return false }
    }

    // Captures keep the camera's native resolution and codec. If Photos
    // rejects every lossless form, the original stays pending (retry/Files).
    static func save(_ file: URL, video: Bool, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        performExport(file, completion: completion) { finished in
            saveNative(file, video: video, completion: finished)
        }
    }
    // Debug-only capture trace in the diagnostics file (no names or addresses).
    static func trace(_ message: @autoclosure () -> String) {
        #if DEBUG
        DiagnosticsFile.append("Capture: " + message())
        #endif
    }

    private static func performExport(_ file: URL, completion: @escaping @MainActor @Sendable (Bool) -> Void,
                                      work: (@escaping @MainActor @Sendable (Bool) -> Void) -> Void) {
        trace("export \(file.pathExtension), \((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1) bytes")
        guard inFlight.insert(file).inserted else { trace("already in flight"); completion(false); return }
        notifyPending()
        if TestHooks.failFirstImport, !injectedFailureUsed {
            injectedFailureUsed = true
            inFlight.remove(file)
            notifyPending()
            completion(false)
            return
        }
        work { success in
            inFlight.remove(file)
            notifyPending()
            completion(success)
        }
    }
    private static func saveNative(_ file: URL, video: Bool, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        // Try original media first. VLC muxes HEVC as hev1, which Photos
        // rejects: try a lossless hvc1 rewrap, then an AVFoundation MOV repack,
        // keeping the original pending if all fail.
        importFile(file, video: video, date: captureDate(file)) { success in
            if success {
                try? FileManager.default.removeItem(at: file)
                completion(true)
            } else if video {
                repack(file, completion: completion)
            } else { completion(false) }
        }
    }

    // VLC's HEVC recordings are 'hev1' MP4s: rewrap losslessly as 'hvc1' MOV
    // first; other files go straight to the AVFoundation passthrough repack.
    private static func repack(_ file: URL, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        Task { @MainActor in
            let rewrapped = await HEVCRewrap.rewrap(file)
            #if DEBUG
            log.info("HEVC rewrap: \(rewrapped != nil ? "hvc1 MOV" : "not applicable or failed", privacy: .public)")
            trace("HEVC rewrap: \(rewrapped != nil ? "hvc1 MOV" : "not applicable or failed")")
            #endif
            guard let rewrapped else { passthrough(file, completion: completion); return }
            importFile(rewrapped, video: true, date: captureDate(file)) { success in
                try? FileManager.default.removeItem(at: rewrapped)
                if success {
                    try? FileManager.default.removeItem(at: file)
                    completion(true)
                } else { passthrough(file, completion: completion) }
            }
        }
    }

    private static func passthrough(_ file: URL, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let asset = AVURLAsset(url: file)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            completion(false); return
        }
        let type: AVFileType
        if session.supportedFileTypes.contains(.mov) { type = .mov }
        else if session.supportedFileTypes.contains(.mp4) { type = .mp4 }
        else { completion(false); return }
        let converted = workFile(type == .mov ? "mov" : "mp4")
        session.outputURL = converted
        session.outputFileType = type
        nonisolated(unsafe) let exporter = session // the completion reads only its status
        trace("passthrough export started")
        exporter.exportAsynchronously {
            DispatchQueue.main.async {
                trace("passthrough export status \(exporter.status.rawValue)")
                guard exporter.status == .completed else {
                    try? FileManager.default.removeItem(at: converted); completion(false); return
                }
                importFile(converted, video: true, date: captureDate(file)) { success in
                    try? FileManager.default.removeItem(at: converted)
                    if success { try? FileManager.default.removeItem(at: file) }
                    completion(success)
                }
            }
        }
    }

    private static var injectedFailureUsed = false
    // When the capture was made (a retry can be much later).
    private static func captureDate(_ file: URL) -> Date? {
        try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    private static func importFile(_ file: URL, video: Bool, date: Date?, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            if let date { request.creationDate = date }
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = video ? "RTSP-Recording.\(file.pathExtension)" : "RTSP-Snapshot.png"
            request.addResource(with: video ? .video : .photo, fileURL: file, options: options)
        } completionHandler: { success, error in
            #if DEBUG
            let nsError = error as NSError?
            log.info("Photos import (\(file.pathExtension, privacy: .public)): \(success, privacy: .public) \(nsError?.domain ?? "-", privacy: .public) \(nsError?.code ?? 0, privacy: .public)")
            DiagnosticsFile.append("Capture: Photos import \(file.pathExtension): \(success) \(nsError?.domain ?? "-") \(nsError?.code ?? 0)")
            #endif
            DispatchQueue.main.async { completion(success) }
        }
    }

    static func discardPending() -> Int {
        for file in pendingFiles { try? FileManager.default.removeItem(at: file) }
        notifyPending()
        return pendingFiles.count
    }

    static func retryPending(_ completion: @escaping @MainActor @Sendable (Int, Int) -> Void) {
        trace("retry requested")
        authorize { allowed in
            let files = pendingFiles
            trace("retry: allowed \(allowed), \(files.count) pending, \(inFlight.count) in flight")
            guard allowed else { completion(0, files.count); return }
            @MainActor func next(_ index: Int, _ count: Int) {
                guard index < files.count else { completion(count, pendingFiles.count); return }
                let file = files[index]
                let video = file.pathExtension.lowercased() != "png"
                if video, let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes < 4096 {
                    try? FileManager.default.removeItem(at: file) // header-only, never importable
                    next(index + 1, count); return
                }
                if video, !["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased()) {
                    let moved = saveToFiles(file, cameraName: nil) // Photos can't play AVI/MKV
                    next(index + 1, count + (moved ? 1 : 0)); return
                }
                let finished: @MainActor @Sendable (Bool) -> Void = { success in next(index + 1, count + (success ? 1 : 0)) }
                save(file, video: video, completion: finished)
            }
            next(0, 0)
        }
    }
}

#if canImport(MobileVLCKit)
@MainActor final class StreamCapture: NSObject, VLCMediaPlayerDelegate {
    private enum Phase { case idle, authorizing, snapshot, recording, finishing }
    private var phase = Phase.idle {
        // Auto-lock would background the app and end the recording.
        didSet { if (phase == .recording) != (oldValue == .recording) { UIApplication.shared.isIdleTimerDisabled = phase == .recording } }
    }
    private var player: VLCMediaPlayer?
    private var folder: URL?
    private var timeout: DispatchWorkItem?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var generation = UUID()
    private var releaseAfterFinalization: (() -> Void)?
    private var finalizingRecording = false
    private var excludedAudioTrack: Int32?
    private var includesAudio = true
    private var recordingSize = CGSize.zero
    private var recordingStarted: TimeInterval = 0
    private var pendingStop: DispatchWorkItem?
    // Camera's time between keyframes; nil uses the codec default.
    var keyframeInterval: Double?
    private var keyframes = KeyframeTiming.automatic(isH264: false)
    private var countdown: Timer?
    private var stopDeadline: TimeInterval?
    private var recordingNote = ""
    private static var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var fileHandled = false // VLC callback or folder fallback, never both
    var onChange: ((String) -> Void)?
    // Written into each saved photo and video (camera name and rtsp://host:port).
    var metadata: CaptureMetadata?
    var canCapture: Bool { phase == .idle }
    var isRecording: Bool { phase == .recording }
    // Stop was requested; recording continues to the next keyframe.
    var stopPending: Bool { pendingStop != nil }
    var isBusy: Bool { phase != .idle }
    // Still needs the live player: before the file is finished, or while VLC
    // finalizes a recording. Tagging and Photos import don't need it.
    var holdsPlayer: Bool { phase != .idle && (!fileHandled || finalizingRecording) }

    private func makeFolder() throws -> URL {
        let dir = CaptureLibrary.workFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // libVLC keeps the first recording path for the life of the player's input
    // and ignores later paths (reproduced: the second recording of a viewing
    // session was written into the first, already deleted, folder). Each player
    // therefore records every time into its own folder, recreated empty.
    private static var recordingFolderKey: UInt8 = 0
    private func recordingFolder(for player: VLCMediaPlayer) throws -> URL {
        let dir: URL
        if let existing = objc_getAssociatedObject(player, &Self.recordingFolderKey) as? URL {
            dir = existing
            try? FileManager.default.removeItem(at: dir) // leftovers are never part of this capture
        } else {
            dir = CaptureLibrary.workFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            objc_setAssociatedObject(player, &Self.recordingFolderKey, dir, .OBJC_ASSOCIATION_RETAIN)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func snapshot(_ candidate: VLCMediaPlayer) {
        authorize(candidate, recording: false)
    }

    func record(_ candidate: VLCMediaPlayer, includeAudio: Bool = true) {
        authorize(candidate, recording: true, includeAudio: includeAudio)
    }

    private func authorize(_ candidate: VLCMediaPlayer, recording: Bool, includeAudio: Bool = true) {
        guard phase == .idle else { return }
        guard candidate.hasVideoOut else { onChange?("Video is not ready. Try again."); return }
        // 8K recordings grow by several MB per second and are copied while saving.
        if recording, let free = CaptureLibrary.freeSpace, free < 2_000_000_000 {
            onChange?("Not enough storage to record. Free up space on this iPhone."); return
        }
        phase = .authorizing
        fileHandled = false
        let token = UUID()
        generation = token
        player = candidate
        onChange?("Waiting for Photos permission…")
        CaptureLibrary.authorize { [weak self] allowed in
            guard let self, self.generation == token, self.phase == .authorizing else { return }
            guard allowed else { self.complete("To save captures, allow Photos access in Settings."); return }
            guard candidate.hasVideoOut else { self.complete("Video is not ready."); return }
            do {
                let dir = try recording ? self.recordingFolder(for: candidate) : self.makeFolder()
                self.folder = dir
                candidate.delegate = self
                if recording {
                    self.phase = .recording
                    self.beginRecording(candidate, in: dir, includeAudio: includeAudio)
                } else {
                    self.phase = .snapshot
                    candidate.saveVideoSnapshot(at: dir.appendingPathComponent("snapshot.png").path, withWidth: 0, andHeight: 0)
                    self.onChange?("Capturing photo…")
                    // Full-resolution PNG encoding of very large frames takes longer.
                    let size = candidate.videoSize
                    self.armTimeout(seconds: 8 + Double(size.width * size.height) / 4_000_000, message: "Could not capture photo.")
                }
            } catch { self.complete("Could not create capture storage.") }
        }
    }

    private func beginRecording(_ candidate: VLCMediaPlayer, in dir: URL, includeAudio: Bool) {
        guard phase == .recording else { return }
        // VLC's recorder writes AAC into MP4, but G.711/PCM camera audio
        // into AVI/MKV, which Photos rejects: record those without audio.
        let unsupportedAudio = includeAudio && Self.hasNonAACAudio(candidate)
        includesAudio = includeAudio && !unsupportedAudio
        recordingNote = unsupportedAudio ? " · no audio (camera audio format not supported)" : ""
        guard !includesAudio, candidate.currentAudioTrackIndex != -1 else {
            startRecorder(candidate, in: dir); return
        }
        excludedAudioTrack = candidate.currentAudioTrackIndex
        candidate.currentAudioTrackIndex = -1
        guard candidate.currentAudioTrackIndex == -1 else { complete("Could not disable recording audio."); return }
        startRecorder(candidate, in: dir)
    }

    private func startRecorder(_ candidate: VLCMediaPlayer, in dir: URL) {
        // MobileVLCKit 3.7.5 casts libvlc's integer result
        // directly to BOOL: 0/false means success, nonzero/true failure.
        // Re-check this adapter when upgrading the bundled VLC version.
        guard !candidate.startRecording(atPath: dir.path) else { complete("Could not start recording."); return }
        recordingSize = candidate.videoSize
        recordingStarted = Self.clock
        keyframes = keyframeInterval.map(KeyframeTiming.init) ?? .automatic(isH264: Self.isH264(candidate))
        stopDeadline = nil
        showRecordingStatus()
    }

    // Each second while recording: the start countdown (VLC waits for the next
    // keyframe), then the elapsed time, plus the stop countdown once requested.
    private func showRecordingStatus() {
        countdown?.invalidate()
        countdown = nil
        let token = generation
        let show: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.generation == token, self.phase == .recording else { return }
            let now = Self.clock
            let start = self.keyframes.startTime(start: self.recordingStarted)
            guard now >= start else {
                self.onChange?("Recording will start in \(Int((start - now).rounded(.up)))s…"); return
            }
            var text = "Recording " + RecordingClock.text(now - start)
            if let stop = self.stopDeadline { text += " · stops in \(max(1, Int((stop - now).rounded(.up))))s…" }
            self.onChange?(text + self.recordingNote)
        }
        show()
        countdown = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { show() } }
    }

    // User Stop: keep recording until the next keyframe so the file has at
    // least one full GOP and ends on a keyframe (see KeyframeTiming).
    func requestStop() {
        guard phase == .recording, pendingStop == nil else { return }
        let deadline = keyframes.stopTime(start: recordingStarted, request: Self.clock)
        guard deadline - Self.clock > 0.3 else { stopRecording(); return }
        let work = DispatchWorkItem { [weak self] in self?.stopRecording() }
        pendingStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (deadline - Self.clock), execute: work)
        stopDeadline = deadline
        showRecordingStatus()
    }

    // Immediate stop (also on close, background or a resolution change).
    func stopRecording() {
        guard phase == .recording else { return }
        cancelPendingStop()
        phase = .finishing
        finalizingRecording = true
        beginBackgroundTask()
        onChange?("Saving recording…")
        guard player?.stopRecording() == false else {
            complete("Could not stop recording. Capture not saved.", clean: false)
            return
        }
        // Long high-resolution recordings can take a while to finalize: keep
        // waiting for VLC's callback, with a generous final limit.
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.generation == token, self.phase == .finishing else { return }
            self.onChange?("Still saving recording…")
            self.watchForFinishedFile(token, lastSize: -1)
        }
        armTimeout(seconds: 180, message: "Recording did not finalize.", clean: false)
    }

    // If the stream ended while recording, VLC may close the file without the
    // recording callback: use the single file once its size stops changing.
    private func watchForFinishedFile(_ token: UUID, lastSize: Int) {
        guard generation == token, phase == .finishing, let folder else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let size = files.count == 1 ? (try? files[0].resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 : 0
        if size > 0 && size == lastSize {
            finishFile(files[0], video: true)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.watchForFinishedFile(token, lastSize: size)
        }
    }

    // Stream resolution changed while recording: one file has one resolution,
    // so save what was recorded. The user can start a new recording.
    func checkResolution(_ size: CGSize) {
        guard phase == .recording, size.width > 0, recordingSize.width > 0, size != recordingSize else { return }
        stopRecording()
    }

    // VLC's little-endian fourccs: 'h264', 'MJPG'.
    private static func videoCodec(_ player: VLCMediaPlayer, is codecs: Set<UInt32>) -> Bool {
        let tracks = player.media?.tracksInformation as? [[String: Any]] ?? []
        return tracks.contains { track in
            track[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeVideo
                && codecs.contains((track[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value ?? 0)
        }
    }
    private static func isH264(_ player: VLCMediaPlayer) -> Bool { videoCodec(player, is: [0x3436_3268]) }


    private static func hasNonAACAudio(_ player: VLCMediaPlayer) -> Bool {
        let aac: UInt32 = 0x6134_706D // 'mp4a' as VLC's little-endian fourcc
        let tracks = player.media?.tracksInformation as? [[String: Any]] ?? []
        return tracks.contains { track in
            guard track[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeAudio,
                  let codec = (track[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value, codec != 0 else { return false }
            return codec != aac
        }
    }

    // Called before the live player is stopped/released on close, background,
    // or reconnect. A strong reference retains it until the recording callback.
    func interrupt(release: @escaping () -> Void) {
        if phase == .recording || finalizingRecording {
            let previous = releaseAfterFinalization
            releaseAfterFinalization = { previous?(); release() }
            if phase == .recording { stopRecording() }
        } else {
            if phase == .authorizing || phase == .snapshot { complete("Capture interrupted.") }
            release()
        }
    }

    private func restoreAudioTrack() {
        if let track = excludedAudioTrack {
            player?.currentAudioTrackIndex = track
            excludedAudioTrack = nil
        }
    }

    private func releaseFinalizedPlayer() {
        restoreAudioTrack()
        finalizingRecording = false
        let callback = releaseAfterFinalization
        releaseAfterFinalization = nil
        callback?()
    }

    nonisolated func mediaPlayerSnapshot(_ notification: Notification) {
        // Never capture the player itself: the block's release on the main
        // thread could drop its last reference there (see VLCTeardown).
        let sender = (notification.object as AnyObject?).map(ObjectIdentifier.init)
        DispatchQueue.main.async { [self] in
            guard phase == .snapshot, let folder, let player, sender == ObjectIdentifier(player) else { return }
            // The list thumbnail reports through this callback too. If it
            // arrives late, the photo is not written yet: wait for the photo's
            // own callback (the photo timeout still applies).
            let file = folder.appendingPathComponent("snapshot.png")
            guard ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 else {
                CaptureLibrary.trace("snapshot callback before the photo was written; waiting")
                return
            }
            finishFile(file, video: false)
        }
    }

    nonisolated func mediaPlayer(_ sender: VLCMediaPlayer, recordingStoppedAtPath path: String) {
        let sender = ObjectIdentifier(sender) // never capture the player (see VLCTeardown)
        DispatchQueue.main.async { [self] in
            guard let player, sender == ObjectIdentifier(player), phase == .recording || phase == .finishing else { return }
            phase = .finishing
            beginBackgroundTask()
            finishFile(URL(fileURLWithPath: path), video: true)
        }
    }

    // Recording stopped before the camera's next keyframe: VLC wrote no video.
    // Cameras with long keyframe intervals (or "smart" codecs) need longer recordings.
    private static let noKeyframeMessage = "Stopped before the camera's next keyframe, so no video was recorded. Record longer."

    private func finishFile(_ file: URL, video: Bool) {
        guard !fileHandled else { return }
        fileHandled = true
        timeout?.cancel()
        var file = file
        var inFolder = folder.map { file.deletingLastPathComponent().resolvingSymlinksInPath().path == $0.resolvingSymlinksInPath().path } ?? false
        let folderContents = folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        // VLC reports the path of the file it last opened; if it wrote no file
        // this time, that is an earlier capture's. A single file in this
        // capture's folder is the real result.
        if !inFolder, video, folderContents.count == 1 {
            file = folderContents[0]
            inFolder = true
        }
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        #if DEBUG
        // Booleans and sizes only: VLC's file names can contain stream metadata.
        CaptureLibrary.log.info("Capture file: video \(video, privacy: .public), in folder \(inFolder, privacy: .public), bytes \(bytes, privacy: .public), files in folder \(folderContents.count, privacy: .public)")
        #endif
        if video, folderContents.isEmpty {
            noVideoRecorded(); return
        }
        guard inFolder, bytes > 0 else {
            complete("Capture file was unavailable.", clean: false); return
        }
        // VLC can produce a header-only container if recording stops before
        // the next keyframe. A panoramic recording smaller than 4 KiB is
        // not a usable video; it cannot be repaired by a Photos import retry.
        if video && bytes < 4096 {
            noVideoRecorded()
            return
        }
        phase = .finishing
        beginBackgroundTask()
        onChange?(video ? "Saving recording…" : "Saving photo…")
        // Files AVFoundation can read must contain video (not only audio or a
        // header); other containers are kept pending for Files export.
        #if DEBUG
        if !video, let image = UIImage(contentsOfFile: file.path) {
            CaptureLibrary.log.info("Snapshot: \(Int(image.size.width * image.scale), privacy: .public)x\(Int(image.size.height * image.scale), privacy: .public)")
        }
        #endif
        guard video, ["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased()) else {
            saveFinalizedFile(file, video: video); return
        }
        let token = generation
        let checkAudio = !includesAudio
        Task { @MainActor [self] in
            let asset = AVURLAsset(url: file)
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let duration = (try? await videoTracks.first?.load(.timeRange))?.duration ?? .zero
            let audioTracks = checkAudio ? try? await asset.loadTracks(withMediaType: .audio) : []
            guard generation == token, phase == .finishing else { return }
            #if DEBUG
            if let size = try? await videoTracks.first?.load(.naturalSize) {
                CaptureLibrary.log.info("Recording: \(Int(size.width), privacy: .public)x\(Int(size.height), privacy: .public), \(duration.seconds, privacy: .public) s")
            }
            #endif
            guard !videoTracks.isEmpty, duration.seconds > 0 else {
                noVideoRecorded(); return
            }
            // Never export a recording with an unexpected audio track.
            guard let audioTracks, audioTracks.isEmpty || !checkAudio else {
                complete("Could not verify audio-free recording. Not saved."); return
            }
            saveFinalizedFile(file, video: video)
        }
    }

    private func saveFinalizedFile(_ file: URL, video: Bool) {
        // Durable first: move the original out of the work folder (wiped at
        // launch) into Pending Captures before any slow tagging or import.
        let staged: URL
        do { staged = try CaptureLibrary.stage(file, video: video) }
        catch { complete("Could not prepare the capture.", clean: false); return }
        // The finalized file is independent of the decoder now. Release
        // old playback even if tagging or Photos take longer.
        releaseFinalizedPlayer()
        let metadata = self.metadata
        // Photos can't play AVI/MKV (e.g. MJPEG cameras): keep those as files
        // in Documents/Recordings, shown in the Files app and in Finder over USB.
        if video, !["mp4", "mov", "m4v"].contains(staged.pathExtension.lowercased()) {
            let saved = CaptureLibrary.saveToFiles(staged, cameraName: metadata?.cameraName)
            complete(saved ? "Video saved to Files › RTSP Cams" : "Not saved to Files. Export it from Settings.", clean: saved)
            return
        }
        Task { @MainActor [self] in
            var final = staged
            if let metadata { final = await CaptureLibrary.embed(metadata, in: staged, video: video) }
            CaptureLibrary.save(final, video: video) { [self] success in
                complete(success ? (video ? "Video saved to Photos" : "Photo saved to Photos")
                    : "Not saved to Photos. Retry in Settings.")
            }
        }
    }

    private func noVideoRecorded() {
        complete(Self.noKeyframeMessage)
    }

    private func cancelPendingStop() {
        pendingStop?.cancel()
        pendingStop = nil
        countdown?.invalidate()
        countdown = nil
    }

    private func armTimeout(seconds: Double, message: String, clean: Bool = true) {
        timeout?.cancel()
        let work = DispatchWorkItem { [self] in CaptureLibrary.trace("timed out: \(message)"); complete(message, clean: clean) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish camera capture") { [weak self] in
            guard let self else { return }
            self.releaseFinalizedPlayer()
            self.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func complete(_ message: String, clean: Bool = true) {
        generation = UUID()
        cancelPendingStop()
        timeout?.cancel()
        timeout = nil
        restoreAudioTrack()
        player?.delegate = nil
        player = nil
        var message = message
        if !clean, let folder, CaptureLibrary.salvage(folder) > 0 {
            message += " Kept in Settings to retry or export."
        }
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        phase = .idle
        releaseFinalizedPlayer()
        endBackgroundTask()
        onChange?(message)
    }
}
#endif
