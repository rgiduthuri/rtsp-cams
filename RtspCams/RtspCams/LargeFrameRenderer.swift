// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import UIKit
import AVFoundation
import CoreVideo
#if canImport(MobileVLCKit)
@preconcurrency import MobileVLCKit

// VLC's OpenGL ES output cannot show frames larger than the GPU texture limit
// (measured; 4096 on the simulator): it keeps a corner and smears the rest.
// For such cameras VLC decodes into memory at a size within the limit (its
// converter scales with swscale) and this view shows the frames through an
// AVSampleBufferDisplayLayer. Recording copies the camera stream: native size.
private nonisolated(unsafe) var frameViewKey: UInt8 = 0

final class LargeFrameView: UIView {
    // Captured on the main thread; used from VLC's video output thread.
    private let displayLayer: AVSampleBufferDisplayLayer

    let size: CGSize
    private var pool: CVPixelBufferPool?
    // Written by VLC when no pixel buffer is available; never displayed.
    private nonisolated(unsafe) let scratch: UnsafeMutableRawPointer // freed once, in deinit
    private var format: CMVideoFormatDescription?

    // Decoded pictures by id. libVLC documents lock → unlock (decoded) →
    // display (only if shown), so a frame is dropped once both ran, and
    // decoded-but-undisplayed frames are pruned. Callbacks run on VLC threads.
    private final class Frame {
        let buffer: CVPixelBuffer
        var decoded = false
        var displayed = false
        init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
    }
    private let framesLock = NSLock()
    private var frames: [Int: Frame] = [:]
    private var nextID = 1

    private init(size: CGSize) {
        self.size = size
        scratch = UnsafeMutableRawPointer.allocate(byteCount: Int(size.width * size.height) * 4, alignment: 64)
        displayLayer = AVSampleBufferDisplayLayer()
        super.init(frame: .zero)
        layer.addSublayer(displayLayer)
        isUserInteractionEnabled = false
        displayLayer.videoGravity = .resize // the drawable already has the display aspect
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
            kCVPixelBufferBytesPerRowAlignmentKey: 64,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { scratch.deallocate() }

    // Routes the player's video into a new view inside `drawable`; call before play().
    static func attach(to player: VLCMediaPlayer, size: CGSize, in drawable: UIView) -> LargeFrameView? {
        guard let api = LibVLCVideo.shared, let mp = LibVLCVideo.handle(of: player) else { return nil }
        let view = LargeFrameView(size: size)
        guard let probe = view.makeBuffer() else { return nil }
        let pitch = CVPixelBufferGetBytesPerRow(probe)
        guard pitch == Int(size.width) * 4 else { return nil } // VLC writes rows at this pitch
        view.frame = drawable.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        drawable.addSubview(view)
        // VLC calls back with an unretained pointer until its player is released,
        // and VLCMediaPlayer.stop() returns before libVLC has stopped: the player
        // object itself keeps the view (and its buffers) alive.
        objc_setAssociatedObject(player, &frameViewKey, view, .OBJC_ASSOCIATION_RETAIN)
        let opaque = Unmanaged.passUnretained(view).toOpaque()
        api.setCallbacks(mp, LargeFrameView.lock, LargeFrameView.unlock, LargeFrameView.display, opaque)
        api.setFormat(mp, "BGRA", UInt32(size.width), UInt32(size.height), UInt32(pitch))
        return view
    }

    private func makeBuffer() -> CVPixelBuffer? {
        guard let pool else { return nil }
        // At most a few frames in flight (each up to ~38 MB at 8K); beyond that
        // VLC decodes into scratch memory and the frame is dropped.
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 6] as CFDictionary
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }

    private static let lock: LibVLCVideo.Lock = { opaque, planes in
        guard let opaque, let planes else { return nil }
        let view = Unmanaged<LargeFrameView>.fromOpaque(opaque).takeUnretainedValue()
        guard let buffer = view.makeBuffer() else { planes[0] = view.scratch; return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        planes[0] = CVPixelBufferGetBaseAddress(buffer)
        return view.framesLock.withLock {
            let id = view.nextID
            view.nextID += 1
            view.frames[id] = Frame(buffer)
            // Frames decoded but never displayed (late) are no longer needed.
            for (old, frame) in view.frames where frame.decoded && old < id - 8 { view.frames[old] = nil }
            return UnsafeMutableRawPointer(bitPattern: id)
        }
    }

    private static let unlock: LibVLCVideo.Unlock = { opaque, picture, _ in
        guard let opaque, let picture else { return }
        let view = Unmanaged<LargeFrameView>.fromOpaque(opaque).takeUnretainedValue()
        let id = Int(bitPattern: picture)
        view.framesLock.withLock {
            guard let frame = view.frames[id], !frame.decoded else { return }
            CVPixelBufferUnlockBaseAddress(frame.buffer, [])
            frame.decoded = true
            if frame.displayed { view.frames[id] = nil }
        }
    }

    private static let display: LibVLCVideo.Display = { opaque, picture in
        guard let opaque, let picture else { return }
        let view = Unmanaged<LargeFrameView>.fromOpaque(opaque).takeUnretainedValue()
        let id = Int(bitPattern: picture)
        let buffer: CVPixelBuffer? = view.framesLock.withLock {
            guard let frame = view.frames[id], !frame.displayed else { return nil }
            if !frame.decoded { CVPixelBufferUnlockBaseAddress(frame.buffer, []); frame.decoded = true }
            frame.displayed = true
            view.frames[id] = nil
            return frame.buffer
        }
        if let buffer { view.enqueue(buffer) }
    }

    // Called on VLC's video output thread only.
    private func enqueue(_ buffer: CVPixelBuffer) {
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: buffer) {
            format = nil
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        if displayLayer.status == .failed { displayLayer.flush() }
        guard displayLayer.isReadyForMoreMediaData else { return } // drop rather than queue
        displayLayer.enqueue(sample)
    }
}

// libVLC's video callback API, exported by the MobileVLCKit dynamic framework
// but not in its Objective-C headers.
struct LibVLCVideo {
    typealias Lock = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> UnsafeMutableRawPointer?
    typealias Unlock = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<UnsafeMutableRawPointer?>?) -> Void
    typealias Display = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    typealias SetCallbacks = @convention(c) (UnsafeMutableRawPointer, Lock?, Unlock?, Display?, UnsafeMutableRawPointer?) -> Void
    typealias SetFormat = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, UInt32, UInt32, UInt32) -> Void

    let setCallbacks: SetCallbacks
    let setFormat: SetFormat

    static let shared: LibVLCVideo? = {
        guard let callbacks = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "libvlc_video_set_callbacks"), // RTLD_DEFAULT
              let format = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "libvlc_video_set_format") else { return nil }
        return LibVLCVideo(setCallbacks: unsafeBitCast(callbacks, to: SetCallbacks.self),
                           setFormat: unsafeBitCast(format, to: SetFormat.self))
    }()

    // VLCMediaPlayer's libvlc_media_player_t (an Objective-C method absent from the headers).
    static func handle(of player: VLCMediaPlayer) -> UnsafeMutableRawPointer? {
        let selector = NSSelectorFromString("libVLCMediaPlayer")
        guard player.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UnsafeMutableRawPointer?
        return unsafeBitCast(player.method(for: selector), to: Getter.self)(player, selector)
    }
}
#endif
