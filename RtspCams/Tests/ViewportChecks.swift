// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation
import CoreGraphics


@main struct ViewportChecks {
    static func main() {
        // 32:9 placeholder, 16:9, 4:3, 1:1 fisheye, 9:16 corridor, 2.28:1, 3.05:1, 3.56:1 panoramas.
        let scenes = [ViewportGeometry.placeholder] + [CGSize(width: 1920, height: 1080), CGSize(width: 2592, height: 1944),
                      CGSize(width: 2880, height: 2880), CGSize(width: 1080, height: 1920), CGSize(width: 4096, height: 1800),
                      CGSize(width: 11040, height: 3616), CGSize(width: 7680, height: 2160)].map(ViewportGeometry.scene(for:))
        let sizes = [CGSize(width: 390, height: 844), CGSize(width: 375, height: 667),
                     CGSize(width: 430, height: 932), CGSize(width: 844, height: 390),
                     CGSize(width: 667, height: 375), CGSize(width: 932, height: 430),
                     CGSize(width: 402, height: 874), CGSize(width: 874, height: 402)]
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            count += 1
        }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a-b) < 0.000001 }
        // Fit area: largest inset per axis, both sides; never below 1 point.
        let fitArea = ViewportGeometry.fitViewport(CGSize(width: 874, height: 402), top: 0, left: 62, bottom: 21, right: 62)
        check(fitArea == CGSize(width: 750, height: 360), "Landscape fit area")
        check(ViewportGeometry.fitViewport(CGSize(width: 402, height: 874), top: 62, left: 0, bottom: 34, right: 0) == CGSize(width: 402, height: 750), "Portrait fit area")
        check(ViewportGeometry.fitViewport(CGSize(width: 10, height: 10), top: 20, left: 20, bottom: 0, right: 0) == CGSize(width: 1, height: 1), "Tiny fit area")
        for image in scenes {
            for (viewport, insets) in [(CGSize(width: 874, height: 402), (CGFloat(0), CGFloat(62), CGFloat(21), CGFloat(62))),
                                       (CGSize(width: 402, height: 874), (CGFloat(62), CGFloat(0), CGFloat(34), CGFloat(0)))] {
                let area = ViewportGeometry.fitViewport(viewport, top: insets.0, left: insets.1, bottom: insets.2, right: insets.3)
                let fit = ViewportGeometry.scales(viewport: area, scene: image).fit
                let size = CGSize(width: image.width * fit, height: image.height * fit)
                // Centered in the full viewport, the fitted scene clears every inset.
                check((viewport.width - size.width) / 2 >= max(insets.1, insets.3) - 0.000001
                      && (viewport.height - size.height) / 2 >= max(insets.0, insets.2) - 0.000001, "Fit clears safe area")
                check(fit <= ViewportGeometry.scales(viewport: viewport, scene: image).fill, "Fit within fill")
            }
        }
        for image in scenes {
        check(image.height == ViewportGeometry.sceneHeight, "Fixed logical scene height")
        for viewport in sizes {
            let (fit, fill) = ViewportGeometry.scales(viewport: viewport, scene: image)
            check(image.width*fit <= viewport.width+0.000001 && image.height*fit <= viewport.height+0.000001, "Fit")
            check(image.width*fill >= viewport.width-0.000001 && image.height*fill >= viewport.height-0.000001, "Fill")
            for scale in [fit, fill, 2*fill, 4*fill] {
                let content = CGSize(width: image.width*scale, height: image.height*scale)
                for x in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
                    for y in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
                        let offset = ViewportGeometry.offset(focus: CGPoint(x:x,y:y), content: content, viewport: viewport)
                        check(offset.x >= 0 && offset.x <= max(0,content.width-viewport.width), "Horizontal bounds")
                        check(offset.y >= 0 && offset.y <= max(0,content.height-viewport.height), "Vertical bounds")
                        for (fraction, actual, length, span) in [(x, offset.x, content.width, viewport.width),
                                                                  (y, offset.y, content.height, viewport.height)] {
                            if length >= span {
                                check(near((actual+span/2)/length, max(span/2/length,min(1-span/2/length,fraction))), "Clamped focus")
                            } else {
                                check(near(actual,0), "Centered undersized axis")
                            }
                        }
                    }
                }
            }
            for scale in [fill, 2*fill, 4*fill] {
                for point in [CGPoint(x:0,y:0), CGPoint(x:image.width/2,y:image.height/2),
                              CGPoint(x:image.width,y:image.height)] {
                    let screen = CGPoint(x:viewport.width*0.3,y:viewport.height*0.7)
                    let r = ViewportGeometry.zoomRect(anchor: point, screen: screen, viewport: viewport, scene: image, scale: scale)
                    check(r.minX >= 0 && r.maxX <= image.width+0.000001 && r.minY >= 0 && r.maxY <= image.height+0.000001, "Zoom rect bounds")
                    check(near(r.width*scale,viewport.width) && near(r.height*scale,viewport.height), "Zoom rect scale")
                    if r.minX > 0 && r.maxX < image.width { check(near((point.x-r.minX)*scale,screen.x), "Horizontal anchor") }
                    if r.minY > 0 && r.maxY < image.height { check(near((point.y-r.minY)*scale,screen.y), "Vertical anchor") }
                }
            }
            // At 2x Fill the central focus survives either orientation.
            let rotated = CGSize(width:viewport.height,height:viewport.width)
            let rotatedFill = ViewportGeometry.scales(viewport: rotated, scene: image).fill
            let content = CGSize(width:image.width*rotatedFill*2,height:image.height*rotatedFill*2)
            let focus = CGPoint(x:0.55,y:0.5)
            let offset = ViewportGeometry.offset(focus:focus,content:content,viewport:rotated)
            check(near((offset.x+rotated.width/2)/content.width,focus.x), "Rotated x focus")
            check(near((offset.y+rotated.height/2)/content.height,focus.y), "Rotated y focus")
        }
            let map = ViewportGeometry.navigator(scene: image)
            check(map.width <= 192 && map.height <= 96 && (map.width == 192 || map.height == 96), "Navigator fits its box")
            check(abs(map.width/map.height - image.width/image.height) < 0.05 * image.width/image.height, "Navigator keeps shape")
        }
        // Drawable: native pixels at screen scale, display aspect, both sides within the limit.
        let d8k = ViewportGeometry.drawable(pixels: CGSize(width: 7680, height: 2160), scene: ViewportGeometry.scene(for: CGSize(width: 7680, height: 2160)), screenScale: 3, limit: 4096)
        check(near(d8k.width * 3, 4096) && abs(d8k.height * 3 - 1152) < 1, "8K capped to simulator limit")
        let dTall = ViewportGeometry.drawable(pixels: CGSize(width: 2160, height: 3840), scene: ViewportGeometry.scene(for: CGSize(width: 2160, height: 3840)), screenScale: 3, limit: 2048)
        check(dTall.height * 3 <= 2048.001 && dTall.width < dTall.height, "Portrait capped on height")
        let dHuge = ViewportGeometry.drawable(pixels: CGSize(width: 11040, height: 3616), scene: ViewportGeometry.scene(for: CGSize(width: 11040, height: 3616)), screenScale: 3, limit: 8192)
        check(dHuge.width * 3 <= 8192.001 && dHuge.height * 3 <= 8192.001, "Huge panorama within limit")
        let dSmall = ViewportGeometry.drawable(pixels: CGSize(width: 854, height: 480), scene: ViewportGeometry.scene(for: CGSize(width: 854, height: 480)), screenScale: 3, limit: 8192)
        check(near(dSmall.width * 3, 854), "Small source keeps native width")
        // Sample aspect ratio: anamorphic 4:3 storage shown 16:9; near-square ignored.
        check(ViewportGeometry.display(coded: CGSize(width: 1440, height: 1080), sampleAspect: 4, 3) == CGSize(width: 1920, height: 1080), "Anamorphic SAR")
        check(ViewportGeometry.display(coded: CGSize(width: 854, height: 480), sampleAspect: 1280, 1281) == CGSize(width: 854, height: 480), "Near-square SAR ignored")
        check(ViewportGeometry.display(coded: CGSize(width: 640, height: 480), sampleAspect: 0, 0) == CGSize(width: 640, height: 480), "Unknown SAR")
        check(ViewportGeometry.sameShape(CGSize(width: 4096, height: 1152), CGSize(width: 7680, height: 2160)), "Resolution change, same shape")
        check(!ViewportGeometry.sameShape(CGSize(width: 1920, height: 1080), CGSize(width: 1440, height: 1080)), "Shape change")
        // Focus survives a shape change at a non-Fit zoom (normalized focus is shape independent).
        for (from, to) in [(ViewportGeometry.scene(for: CGSize(width: 7680, height: 2160)), ViewportGeometry.scene(for: CGSize(width: 16, height: 9))),
                           (ViewportGeometry.scene(for: CGSize(width: 16, height: 9)), ViewportGeometry.scene(for: CGSize(width: 7680, height: 2160)))] {
            let viewport = CGSize(width: 402, height: 874)
            let focus = CGPoint(x: 0.3, y: 0.6)
            let fill = ViewportGeometry.scales(viewport: viewport, scene: from).fill
            let ratio: CGFloat = 2
            let newFill = ViewportGeometry.scales(viewport: viewport, scene: to).fill
            let content = CGSize(width: to.width * newFill * ratio, height: to.height * newFill * ratio)
            let offset = ViewportGeometry.offset(focus: focus, content: content, viewport: viewport)
            check(fill > 0 && near((offset.x + viewport.width/2)/content.width, focus.x) && near((offset.y + viewport.height/2)/content.height, focus.y), "Focus kept across shape change")
        }
        check(StreamAddress.parse("rtsp://192.0.2.1:554/stream") != nil, "RTSP URL")
        check(StreamAddress.parse("rtsp://user:example@camera.invalid/live") != nil, "RTSP authentication URL")
        check(StreamAddress.parse("https://camera.invalid/live") == nil, "Reject non-RTSP URL")
        check(StreamAddress.parse("rtsp:///stream") == nil, "Reject absent host")
        check(StreamAddress.parse("rtsp://camera.invalid:70000/live") == nil, "Reject invalid port")
        // Vendor URL patterns (synthetic hosts).
        for address in ["rtsp://192.0.2.1:554/Streaming/Channels/101", "rtsp://192.0.2.1/cam/realmonitor?channel=1&subtype=0",
                        "rtsp://192.0.2.1/axis-media/media.amp?videocodec=h264&resolution=1920x1080",
                        "rtsp://192.0.2.1:554/h264Preview_01_main", "rtsp://[2001:db8::1]:554/stream1", "RTSP://camera.invalid/live"] {
            check(StreamAddress.parse(address) != nil, "Vendor URL pattern")
        }
        // RTSPS: accepted; VLC uses the tunnel's local plain address with the same login, path and query.
        let secure = StreamAddress.parse("rtsps://synth:p%40ss@192.0.2.1:7441/synthToken?enableSrtp")
        check(secure != nil && StreamAddress.isSecure(secure!), "Accept RTSPS")
        check(StreamAddress.parse("http://192.0.2.1/x") == nil && StreamAddress.parse("rtspx://192.0.2.1/x") == nil, "Other schemes refused")
        check(secure.flatMap { StreamAddress.tunneled($0, port: 50123) }?.absoluteString
              == "rtsp://synth:p%40ss@127.0.0.1:50123/synthToken?enableSrtp", "Tunneled address")
        check(StreamAddress.shareable(URL(string: "rtsps://u:p@192.0.2.1/x")!) == "rtsps://192.0.2.1:322", "RTSPS shareable default port")
        // Unspecified ports: rtsp:// uses 554 (VLC's default too), rtsps:// uses 322 (RFC 7826) via the tunnel.
        for (address, port) in [("rtsp://192.0.2.1/live", 554), ("RTSP://camera.invalid/live", 554), ("rtsp://[2001:db8::1]/stream1", 554),
                                ("rtsp://192.0.2.1:8554/live", 8554), ("rtsps://192.0.2.1/x", 322), ("RTSPS://camera.invalid/x", 322),
                                ("rtsps://192.0.2.1:7441/x", 7441)] {
            check(StreamAddress.port(of: URL(string: address)!) == port, "Default port for \(address)")
        }
        check(StreamAddress.port(of: URL(string: "http://192.0.2.1/x")!) == nil, "No port for other schemes")
        for (address, local) in [("rtsp://192.168.1.20/s", true), ("rtsp://10.0.0.5/s", true), ("rtsp://172.20.1.1/s", true),
                                 ("rtsp://169.254.3.4/s", true), ("rtsp://cam.local/s", true), ("rtsp://cam/s", true),
                                 ("rtsp://[fe80::1]/s", true), ("rtsp://[fd00::5]/s", true), ("rtsp://203.0.113.7/s", false),
                                 ("rtsp://172.32.0.1/s", false), ("rtsp://cam.example.com/s", false), ("rtsp://[2001:db8::1]/s", false)] {
            check(StreamAddress.isLocal(URL(string: address)!) == local, "Local network host: \(address)")
        }
        for (host, literal) in [("192.0.2.1", true), ("2001:db8::1", true), ("[fe80::1]", true), ("cam.example.com", false),
                                ("cam.local", false), ("1.2.3", false), ("256.1.1.1", false)] {
            check(StreamAddress.isIPLiteral(host) == literal, "IP literal: \(host)")
        }
        check(StreamAddress.parse("rtsp://192.0.2.1/live")?.port == nil, "Unspecified RTSP port left to VLC's default (554)")
        check(StreamAddress.shareable(URL(string: "rtsp://u:p@192.0.2.1/live")!) == "rtsp://192.0.2.1:554", "RTSP shareable default port")
        check(StreamAddress.tunneled(URL(string: "rtsps://u:p@192.0.2.1/x?y=1")!, port: 50123)?.absoluteString == "rtsp://u:p@127.0.0.1:50123/x?y=1",
              "RTSPS without a port tunnels with path and query kept")
        // Passwords with URL-reserved characters survive the URL round trip used for VLC and storage.
        for secret in ["p@ss:w#rd%1/?", "a b&c=d", "ünï€ødé", "%41%", "pa;ss[]"] {
            var parts = URLComponents(string: "rtsp://192.0.2.1:554/live")!
            StreamAddress.setCredentials(&parts, user: "us@r:name", password: secret)
            let parsed = parts.url.flatMap { StreamAddress.parse($0.absoluteString) }
            let back = parsed.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            check(back?.user == "us@r:name" && back?.password == secret && back?.host == "192.0.2.1" && back?.path == "/live", "Special-character credentials round trip")
            // Pasted into the address field: moved out intact, address left clean.
            let pasted = parts.url!.absoluteString
            let split = StreamAddress.extractCredentials(pasted)
            check(split?.user == "us@r:name" && split?.password == secret && split?.address == "rtsp://192.0.2.1:554/live", "Pasted credentials extracted")
        }
        check(StreamAddress.extractCredentials("rtsp://192.0.2.1/live") == nil, "No credentials to extract")
        check(StreamAddress.extractCredentials("rtsp://:pw@192.0.2.1/live")?.user == nil, "Empty username extracted as none")
        // Path and query (possible access tokens) split from storable metadata and rejoined exactly.
        for address in ["rtsp://192.0.2.1:7447/synthTokenAbC123", "rtsp://192.0.2.1:7447/synthToken?enableSrtp",
                        "rtsp://192.0.2.1/cam/realmonitor?channel=1&subtype=0", "rtsp://[2001:db8::1]:554/stream1",
                        "rtsp://192.0.2.1/a%20b/c?x=%2F&y", "rtsp://192.0.2.1", "rtsp://192.0.2.1/"] {
            let url = StreamAddress.parse(address)!
            let split = StreamAddress.splitSecret(url)
            let base = split.flatMap { URLComponents(url: $0.base, resolvingAgainstBaseURL: false) }
            check(base?.percentEncodedPath == "" && base?.query == nil && base?.host != nil, "Metadata keeps only scheme, host and port")
            check(split.flatMap { StreamAddress.joinSecret($0.base, $0.secret) } == url, "Path and query rejoined exactly")
        }
        check(StreamAddress.joinSecret(URL(string: "rtsp://192.0.2.1")!, "bad") == nil, "Reject malformed stored path")
        // Address embedded in saved captures: scheme, host and port only.
        let shareable: [(String, String)] = [
            ("rtsp://u:p@192.0.2.1:554/Streaming/Channels/101", "rtsp://192.0.2.1:554"),
            ("rtsp://192.0.2.1:554/user=admin&password=secret&channel=1&stream=0.sdp", "rtsp://192.0.2.1:554"),
            ("rtsp://192.0.2.1/live?User=admin&PWD=secret&channel=2", "rtsp://192.0.2.1:554"),
            ("RTSP://camera.example:7447/synthTokenAbC123", "rtsp://camera.example:7447"),
            ("rtsp://[2001:db8::1]:8554/stream1?username=x", "rtsp://[2001:db8::1]:8554")]
        for (input, expected) in shareable {
            check(StreamAddress.shareable(URL(string: input)!) == expected, "Shareable address \(expected)")
        }
        check(StreamAddress.shareable(URL(fileURLWithPath: "/tmp/x.mp4")) == nil, "No address for local files")
        // Keyframe padding: H.264 automatic 3 s (margin 0.65 s), H.265 5 s.
        let h264 = KeyframeTiming.automatic(isH264: true), hevc = KeyframeTiming.automatic(isH264: false)
        check(h264.gop == 3 && hevc.gop == 5, "Automatic keyframe intervals")
        check(abs(h264.startTime(start: 100) - 103.65) < 1e-9, "Start countdown: one interval")
        check(abs(h264.stopTime(start: 100, request: 101) - 106.65) < 1e-9, "Early Stop: one full interval after the first keyframe")
        check(abs(h264.stopTime(start: 100, request: 120) - 123.65) < 1e-9, "Stop: one interval more")
        let ten = KeyframeTiming(interval: 10)
        check(abs(ten.stopTime(start: 0, request: 30) - 41) < 1e-9, "Configured interval")
        check(KeyframeTiming(interval: 500).gop == 30 && KeyframeTiming(interval: 0).gop == 0.5, "Interval bounds")
        check(RecordingClock.text(0) == "0:00" && RecordingClock.text(7.9) == "0:07" && RecordingClock.text(754) == "12:34"
              && RecordingClock.text(3723) == "1:02:03" && RecordingClock.text(-1) == "0:00", "Recording clock format")
        check(KeyframeTiming.choices.allSatisfy { KeyframeTiming(interval: $0).gop == $0 }, "All setting choices are valid")
        var policy = ConnectionPolicy()
        policy.beginAttempt(at: 100)
        check(policy.observe(at: 114.9, displayed: 0, terminal: false) == .connecting, "Initial timeout not reached")
        check(policy.observe(at: 115, displayed: 0, terminal: false) == .retry, "Initial timeout")
        for delay in [3.0, 10, 20, 30, 60, 60, 60] {
            check(policy.nextRetry() == delay, "Session-friendly backoff, then steady retries")
            policy.beginAttempt(at: 200)
            check(policy.observe(at: 201, displayed: 0, terminal: true) == .retry, "Terminal failure")
        }
        policy.beginAttempt(at: 300)
        check(policy.observe(at: 301, displayed: 2, terminal: false) == .live, "First displayed frame")
        check(policy.observe(at: 303, displayed: 2, terminal: false) == .buffering, "Stalled frame warning")
        check(policy.observe(at: 313, displayed: 2, terminal: false) == .retry, "Stalled video reconnect")
        policy.beginAttempt(at: 400)
        for tick in 1...11 {
            check(policy.observe(at: 400 + Double(tick), displayed: tick * 30, terminal: false) == .live, "Continuous frames")
        }
        check(policy.retries == 0 && policy.nextRetry() == 3, "Stable playback resets backoff")
        policy.beginAttempt(at: 500)
        _ = policy.observe(at: 501, displayed: 1, terminal: false)
        _ = policy.observe(at: 511, displayed: 2, terminal: false)
        check(policy.retries == 1, "Sparse frames do not reset retry budget")
        // Data flowing without frames (long keyframe interval) extends startup.
        policy.beginAttempt(at: 600)
        for tick in stride(from: 1.0, through: 29.0, by: 1.0) {
            check(policy.observe(at: 600 + tick, displayed: 0, terminal: false, receiving: true) == .connecting, "Receiving extends startup")
        }
        check(policy.observe(at: 630, displayed: 0, terminal: false, receiving: true) == .retry, "Receiving startup cap")
        policy.beginAttempt(at: 700)
        _ = policy.observe(at: 702, displayed: 0, terminal: false, receiving: true)
        check(policy.observe(at: 714, displayed: 0, terminal: false) == .connecting, "Recent data before 15 s")
        check(policy.observe(at: 715, displayed: 0, terminal: false) == .retry, "Data stopped: normal startup timeout")
        policy.beginAttempt(at: 800)
        _ = policy.observe(at: 812, displayed: 0, terminal: false, receiving: true)
        check(policy.observe(at: 816, displayed: 0, terminal: false) == .connecting, "Data within gap after 15 s")
        check(policy.observe(at: 817.5, displayed: 0, terminal: false) == .retry, "Data gap after 15 s")
        // After video: a long keyframe gap while data flows is not a stall.
        policy.beginAttempt(at: 900)
        _ = policy.observe(at: 901, displayed: 5, terminal: false)
        for tick in stride(from: 2.0, through: 30.0, by: 1.0) {
            check(policy.observe(at: 900 + tick, displayed: 5, terminal: false, receiving: true) != .retry, "Data flowing: wait for next keyframe")
        }
        check(policy.observe(at: 931, displayed: 5, terminal: false, receiving: true) == .retry, "Flowing stall cap")
        storeChecks(check)
        print("\(count) Swift geometry, stream-address, connection-policy, camera-store and capture-metadata assertions passed across \(scenes.count) scene shapes and \(sizes.count) viewport sizes")
    }
}
