// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import AVFoundation
import CoreMedia

// MobileVLCKit 3.7.5 records HEVC as an 'hev1' MP4, which Photos rejects, and an
// AVFoundation passthrough export keeps that tag. Copy the same compressed
// samples into an 'hvc1' MOV (parameter sets in the sample description).
// Lossless: no decoding or re-encoding.
enum HEVCRewrap {
    private static let hev1: FourCharCode = 0x6865_7631 // 'hev1'

    /// A rewrapped temporary .mov, or nil when the file is not hev1 or rewrap fails.
    static func rewrap(_ file: URL) async -> URL? { await copy(file, requireHEV1: true, metadata: []) }

    /// A lossless .mov copy of any MP4/MOV recording carrying `metadata`
    /// (hev1 video becomes hvc1 on the way), or nil on failure.
    static func remux(_ file: URL, metadata: [AVMetadataItem]) async -> URL? {
        await copy(file, requireHEV1: false, metadata: metadata)
    }

    private static func copy(_ file: URL, requireHEV1: Bool, metadata: [AVMetadataItem]) async -> URL? {
        let asset = AVURLAsset(url: file)
        guard let tracks = try? await asset.load(.tracks),
              let video = tracks.first(where: { $0.mediaType == .video }),
              let source = try? await video.load(.formatDescriptions).first else { return nil }
        let isHEV1 = CMFormatDescriptionGetMediaSubType(source) == hev1
        guard isHEV1 || !requireHEV1 else { return nil }
        // The parameter sets come from hvcC. Some cameras leave the VPS out of
        // the SDP (e.g. Hikvision H.265); VLC then writes hev1 without hvcC, and
        // VPS/SPS/PPS are taken from the first frames, where they arrive in-band.
        var target: CMFormatDescription?
        if isHEV1 {
            var header = parameterSets(of: source)
            if header.sets.isEmpty { header.sets = inBandParameterSets(asset, video, length: Int(header.length)) }
            guard let description = hvc1Description(header.sets, length: header.length, source: source) else { return nil }
            target = description
        }
        let output = CaptureLibrary.workFile("mov")
        guard let reader = try? AVAssetReader(asset: asset),
              let writer = try? AVAssetWriter(outputURL: output, fileType: .mov) else { return nil }
        writer.metadata = metadata
        var pairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput, CMFormatDescription?)] = []
        var start = CMTime.positiveInfinity
        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            let isVideo = track == video
            let hint = isVideo && target != nil ? target : try? await track.load(.formatDescriptions).first
            if let range = try? await track.load(.timeRange) { start = CMTimeMinimum(start, range.start) }
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            out.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            if isVideo, let transform = try? await track.load(.preferredTransform) { input.transform = transform }
            guard reader.canAdd(out), writer.canAdd(input) else { return nil }
            reader.add(out)
            writer.add(input)
            pairs.append((out, input, isVideo ? target : nil))
        }
        guard reader.startReading(), writer.startWriting() else {
            reader.cancelReading(); writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        writer.startSession(atSourceTime: start.isNumeric ? start : .zero)
        // Tracks are interleaved in the file: drain them concurrently, or the
        // reader stalls one track while waiting for the other to be consumed.
        // The first failure cancels everything so no track waits forever.
        let state = DrainState(count: pairs.count)
        nonisolated(unsafe) let sharedReader = reader, sharedWriter = writer
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for _ in pairs { group.enter() }
            for (index, (pairOutput, pairInput, format)) in pairs.enumerated() {
                // Each pair is used only on its own serial queue.
                nonisolated(unsafe) let out = pairOutput, input = pairInput
                let queue = DispatchQueue(label: "HEVCRewrap.\(index)")
                let clock = SampleClock()
                input.requestMediaDataWhenReady(on: queue) {
                    while !state.isFinished(index) && input.isReadyForMoreMediaData {
                        let next = out.copyNextSampleBuffer()
                        // Marker buffers carry no media data; skip them.
                        if let next, CMSampleBufferGetNumSamples(next) == 0 { continue }
                        guard let next else { // end of track (or cancelled)
                            if state.finish(index), sharedWriter.status == .writing { input.markAsFinished() }
                            state.leave(index, group)
                            return
                        }
                        guard !state.failed, let sample = format.map({ retag(next, $0) }) ?? next,
                              sharedWriter.status == .writing, input.append(clock.forward(sample)) else {
                            if state.fail() {
                                sharedReader.cancelReading()
                                sharedWriter.cancelWriting()
                            }
                            for other in 0..<state.count { state.leave(other, group) }
                            return
                        }
                    }
                }
            }
            group.notify(queue: .global()) { done.resume() }
        }
        if !state.failed, writer.status == .writing { await writer.finishWriting() }
        guard !state.failed, reader.status == .completed, writer.status == .completed else {
            if reader.status == .reading { reader.cancelReading() }
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        return output
    }

    // Keeps decode times increasing: some recordings have two frames with the
    // same timestamp, which the writer and Photos reject. A repeated time moves
    // 1 ms past the previous frame. Used only on its own track's queue.
    private final class SampleClock: @unchecked Sendable {
        private var last = CMTime.invalid
        func forward(_ sample: CMSampleBuffer) -> CMSampleBuffer {
            var timing = CMSampleTimingInfo()
            guard CMSampleBufferGetNumSamples(sample) == 1,
                  CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr else { return sample }
            let decode = timing.decodeTimeStamp.isValid ? timing.decodeTimeStamp : timing.presentationTimeStamp
            guard decode.isNumeric else { return sample }
            guard last.isValid, decode <= last else { last = decode; return sample }
            let shift = CMTimeAdd(CMTimeSubtract(last, decode), CMTime(value: 1, timescale: 1000))
            if timing.decodeTimeStamp.isValid { timing.decodeTimeStamp = CMTimeAdd(timing.decodeTimeStamp, shift) }
            timing.presentationTimeStamp = CMTimeAdd(timing.presentationTimeStamp, shift)
            var copy: CMSampleBuffer?
            guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                                        sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr,
                  let copy else { return sample }
            last = CMTimeAdd(decode, shift)
            return copy
        }
    }

    // Per-track completion and a shared failure flag for the concurrent drain.
    private final class DrainState: @unchecked Sendable {
        let count: Int
        private let lock = NSLock()
        private var finished: [Bool]
        private var left: [Bool]
        private var didFail = false
        init(count: Int) { self.count = count; finished = Array(repeating: false, count: count); left = finished }
        var failed: Bool { lock.withLock { didFail } }
        func isFinished(_ i: Int) -> Bool { lock.withLock { finished[i] || didFail } }
        // True only for the first call for this track.
        func finish(_ i: Int) -> Bool { lock.withLock { defer { finished[i] = true }; return !finished[i] } }
        // True only for the first failure.
        func fail() -> Bool { lock.withLock { defer { didFail = true }; return !didFail } }
        func leave(_ i: Int, _ group: DispatchGroup) {
            let first = lock.withLock { defer { left[i] = true; finished[i] = true }; return !left[i] }
            if first { group.leave() }
        }
    }

    private static func parameterSets(of source: CMFormatDescription) -> (sets: [Data], length: Int32) {
        var count = 0
        var length: Int32 = 4
        guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(source, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: &length) == noErr, count > 0 else {
            return ([], (1...4).contains(length) ? length : 4)
        }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(source, parameterSetIndex: index,
                    parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { return ([], length) }
            sets.append(Data(bytes: pointer, count: size))
        }
        return (sets, length)
    }

    // VPS, SPS and PPS (NAL types 32-34) from the first frames' length-prefixed NAL units.
    private static func inBandParameterSets(_ asset: AVAsset, _ track: AVAssetTrack, length: Int) -> [Data] {
        guard (1...4).contains(length), let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        defer { reader.cancelReading() }
        var found: [Int: Data] = [:]
        for _ in 0..<60 where found.count < 3 {
            guard let buffer = output.copyNextSampleBuffer() else { break }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var bytes = Data(count: CMBlockBufferGetDataLength(block))
            let copied = bytes.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count, destination: raw.baseAddress!)
            }
            guard copied == noErr else { continue }
            var offset = 0
            while offset + length <= bytes.count {
                let size = bytes[offset..<offset + length].reduce(0) { $0 << 8 | Int($1) }
                let start = offset + length
                guard size > 0, start + size <= bytes.count else { break }
                let type = Int(bytes[start] >> 1) & 0x3f
                if (32...34).contains(type), found[type] == nil { found[type] = bytes.subdata(in: start..<start + size) }
                offset = start + size
            }
        }
        return found.count == 3 ? [32, 33, 34].compactMap { found[$0] } : []
    }

    private static func hvc1Description(_ sets: [Data], length: Int32, source: CMFormatDescription) -> CMFormatDescription? {
        // Only VPS, SPS and PPS (NAL types 32-34): VLC's hvcC can also carry SEI
        // (e.g. 8K recordings), which Core Media rejects in a format description.
        let sets = sets.filter { $0.first.map { (32...34).contains(Int($0 >> 1) & 0x3F) } ?? false }
        guard !sets.isEmpty else { return nil }
        // Keep colour and pixel-aspect information; never the original (hev1)
        // sample entry or atoms, which the hvc1 description replaces.
        let source = (CMFormatDescriptionGetExtensions(source) as? [CFString: Any]) ?? [:]
        let keys = [kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction,
                    kCMFormatDescriptionExtension_YCbCrMatrix, kCMFormatDescriptionExtension_PixelAspectRatio,
                    kCMFormatDescriptionExtension_FullRangeVideo, kCMFormatDescriptionExtension_FieldCount]
        let extensions = source.filter { keys.contains($0.key) }
        let buffers = sets.map { data -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: pointer, count: data.count)
            return pointer
        }
        defer { buffers.forEach { $0.deallocate() } }
        var target: CMFormatDescription?
        guard CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count,
                parameterSetPointers: buffers.map { UnsafePointer($0) }, parameterSetSizes: sets.map(\.count),
                nalUnitHeaderLength: length, extensions: extensions.isEmpty ? nil : extensions as CFDictionary,
                formatDescriptionOut: &target) == noErr else { return nil }
        return target
    }

    // Same data and timing under the hvc1 description; keyframe flags kept.
    private static func retag(_ buffer: CMSampleBuffer, _ format: CMFormatDescription) -> CMSampleBuffer? {
        guard let data = CMSampleBufferGetDataBuffer(buffer) else { return nil }
        var timingCount = 0
        CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &timingCount)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: timingCount)
        CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: timingCount, arrayToFill: &timing, entriesNeededOut: &timingCount)
        var sizeCount = 0
        CMSampleBufferGetSampleSizeArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &sizeCount)
        var sizes = [Int](repeating: 0, count: sizeCount)
        CMSampleBufferGetSampleSizeArray(buffer, entryCount: sizeCount, arrayToFill: &sizes, entriesNeededOut: &sizeCount)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: data, formatDescription: format,
                sampleCount: CMSampleBufferGetNumSamples(buffer),
                sampleTimingEntryCount: timingCount, sampleTimingArray: timing,
                sampleSizeEntryCount: sizeCount, sampleSizeArray: sizes,
                sampleBufferOut: &result) == noErr, let result else { return nil }
        if let source = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[CFString: Any]],
           let target = CMSampleBufferGetSampleAttachmentsArray(result, createIfNecessary: true) as? [NSMutableDictionary] {
            for (from, to) in zip(source, target) {
                for (key, value) in from { to[key] = value }
            }
        }
        return result
    }
}
