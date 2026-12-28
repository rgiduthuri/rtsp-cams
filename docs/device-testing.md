# Device testing

## Setup
- Connect an unlocked iPhone by USB, accept the trust prompt, and enable Developer Mode under Settings > Privacy & Security if requested. Restart and confirm Developer Mode.
- Open RtspCams/RtspCams.xcodeproj and select the connected phone as the run destination. Set your own development team and bundle ID locally; don't commit them.
- Build Debug and run. Keep both phone and camera on the same local network. Approve Local Network and Photos add-only permissions when required. Never include RTSP URLs or credentials in logs or screenshots.
- Debug builds also append the numeric diagnostics to the app's `Library/Caches/diagnostics.log` (copy it with `xcrun devicectl device copy from --domain-type appDataContainer`), including a TCP check of the camera's port and a capture/retry trace. `RTSPCAMS_OPEN_CAMERA` (launch environment, Debug only) opens a saved camera by name or a stream address directly, without saving it.
- UI tests run only in Debug (they stop if the app isn't in its isolated test storage). For tests against a camera simulator on the Mac, the phone must reach the Mac: Wi-Fi client/AP isolation blocks it.

## Device-only behavior
- VLC's RTSP client (live555) looks up the phone's own address with a multicast self-test that iOS blocks, stalling about 10 s before contacting the camera. The app sets that address from the route toward the camera before each connection.
- VLC's OpenGL ES output decodes 7680×2160 but displays nothing, although the GPU reports a 16384 limit. Frames wider than 3840 use the app's large-frame view (native size).

## Performance matrix
Run a 60-second baseline and a 5-minute steady-state trial per stream, recording source codec, resolution, configured FPS, and transport. Repeat with the live speaker enabled, and during recording. Use the Xcode Debug navigator for CPU and memory; use Instruments for allocations, animation hitches and energy/thermal behavior. The Debug console logs numeric first-frame latency, five-second displayed FPS, VLC lost-frame totals, thermal state (0 nominal, 1 fair, 2 serious, 3 critical) and recording state under RTSPCameraViewer/PlaybackPerformance. First-frame latency is sampled at 0.5-second intervals; it is not end-to-end camera latency.

| Test | Expected |
| --- | --- |
| 4K live (16:9, 32:9 or other shapes) | Stable playback, source FPS approached, gestures and rotation maintain video session; navigator and Fit/Fill match the camera's shape |
| 8K 7680×2160 live | Record actual FPS, dropped frames, CPU, peak memory and thermal state; observe hardware decoding and stability |
| Capture audio ON, speaker OFF | Video saved with camera audio, no live sound |
| Capture audio OFF, speaker ON | Live sound before/after recording, temporarily muted during video recording; saved video has no audio track |
| 8K 7680×2160 display | Whole frame rendered (no smeared right/bottom region), native detail at max zoom. Debug log "First frame … VLC output/large-frame view, GPU limit N" shows which path and the measured limit |
| 8K recording | Native 7680×2160 kept: original, then lossless hvc1 rewrap/repack; if Photos rejects all, the original stays pending with retry and Files export (no 4K conversion) |
| Short recordings / keyframe padding | Set Time Between Keyframes to the camera's I-frame interval; a 1 s press shows both countdowns and saves at least one full interval; Photos Info shows camera name and rtsp://host:port only |
| Background while recording | Finalize safely and save or retain pending original; verify retry and Files export |
| G.711/PCM camera audio | Recording saved without audio and labeled so; AAC cameras keep audio |
| Live audio muted | Check whether other apps' audio is interrupted while live audio is muted (audio is still decoded) |
| Password challenge | Prompt for credentials if missing; no password or URL in logs |
| Privacy | App switcher shows the cover, not camera video; existing cameras still open after updating (saved path moved to Keychain); SHA-256 Digest cameras authenticate |

Inspect actual saved video metadata (dimensions, codec, audio tracks, duration, smooth playback). Measure repeated capture start/stop and compare playback FPS with/without recording. Do not treat simulator results as evidence of iPhone hardware performance.
