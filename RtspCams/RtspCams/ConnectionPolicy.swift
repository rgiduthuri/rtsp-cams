// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation

// Monotonic time, independent of UIKit and VLC. A vout existing is not proof
// that a stream is alive: require displayed pictures to advance.
struct ConnectionPolicy {
    enum Observation: Equatable { case connecting, live, buffering, retry }
    static let startupTimeout: TimeInterval = 15
    // Data is arriving but no picture yet (long camera keyframe interval):
    // wait longer, as long as data keeps flowing.
    static let receivingStartupTimeout: TimeInterval = 30
    static let dataGap: TimeInterval = 5
    static let stallTimeout: TimeInterval = 12
    static let stableInterval: TimeInterval = 10
    // Many cameras allow 1–3 RTSP sessions and keep an abandoned session for
    // about a minute, so back off slowly, then keep trying while visible.
    static let retryDelays: [TimeInterval] = [3, 10, 20, 30, 60]

    private(set) var retries = 0
    private var started: TimeInterval = 0
    private var firstFrame: TimeInterval?
    private var lastFrame: TimeInterval?
    private var frames = 0
    private var lastData: TimeInterval?

    mutating func beginAttempt(at now: TimeInterval) {
        started = now
        firstFrame = nil
        lastFrame = nil
        frames = 0
        lastData = nil
    }

    mutating func observe(at now: TimeInterval, displayed: Int, terminal: Bool, receiving: Bool = false) -> Observation {
        if terminal { return .retry }
        if receiving { lastData = now }
        if displayed > frames {
            frames = displayed
            if let lastFrame, now - lastFrame >= 2 { firstFrame = now }
            firstFrame = firstFrame ?? now
            lastFrame = now
            if let firstFrame, now - firstFrame >= Self.stableInterval { retries = 0 }
        }
        let flowing = lastData.map { now - $0 < Self.dataGap } ?? false
        guard let lastFrame else {
            let limit = flowing ? Self.receivingStartupTimeout : Self.startupTimeout
            return now - started >= limit ? .retry : .connecting
        }
        // Long or dynamic keyframe intervals: wait for the next keyframe while data arrives.
        if now - lastFrame >= (flowing ? Self.receivingStartupTimeout : Self.stallTimeout) { return .retry }
        return now - lastFrame >= 2 ? .buffering : .live
    }

    mutating func nextRetry() -> TimeInterval {
        let delay = Self.retryDelays[min(retries, Self.retryDelays.count - 1)]
        retries += 1
        return delay
    }
}

// MARK: - Keyframe padding for recordings

// VLC starts a recording at the first keyframe it receives and reports no
// keyframes while recording. Using the camera's time between keyframes (its
// setting, or a codec default), a recording is padded by one interval at each
// end: the start countdown covers the wait for the first keyframe, and Stop
// records one more interval, so a saved video has at least one full group of
// pictures and ends past a keyframe.
struct KeyframeTiming: Equatable {
    // Automatic setting: 3 s for H.264, 5 s for H.265 and other
    // or unknown codecs.
    static let h264Interval = 3.0
    static let otherInterval = 5.0
    static let choices: [Double] = [1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 30]
    let gop: Double

    init(interval: Double) { gop = min(30, max(0.5, interval)) }
    static func automatic(isH264: Bool) -> KeyframeTiming { KeyframeTiming(interval: isH264 ? h264Interval : otherInterval) }

    // Covers network jitter and frame-rate rounding.
    var margin: Double { 0.5 + 0.05 * gop }

    // End of the start countdown: the first keyframe arrives within one interval.
    func startTime(start: Double) -> Double { start + gop + margin }

    // Stop one interval after Stop, and at least one full interval after the first keyframe.
    func stopTime(start: Double, request: Double) -> Double {
        max(request + gop, start + 2 * gop) + margin
    }
}

// Elapsed recording time: "0:07", "12:34", "1:02:03".
enum RecordingClock {
    static func text(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
