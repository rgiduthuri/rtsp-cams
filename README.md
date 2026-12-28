# RTSP Cams

An iPhone app for viewing and recording your own RTSP and RTSPS security
cameras. It's built with SwiftUI and UIKit on MobileVLCKit (libVLC), and needs
iOS 17 or later.

## Features

- **Any RTSP camera:** 16:9, 4:3, panoramic (dual-lens 32:9 and 8:3), fisheye
  and portrait streams, shown at their native resolution up to 8K. Frames
  larger than the GPU texture limit are drawn by a dedicated renderer.
- **Viewer:** smooth pan, pinch and double-tap zoom, vertical tilt when zoomed,
  Fit, Fill and Reset, a navigator for wide scenes, and rotation. None of these
  restart the stream.
- **Captures at native resolution:**
  - Photos and videos go to Photos. H.265 recordings are rewrapped losslessly
    so Photos accepts them.
  - MJPEG recordings are saved as AVI in Files.
  - A capture Photos can't accept stays in the app to retry or export.
- **Per-camera options:** Capture Audio, transport (Automatic, TCP or UDP) and
  Time Between Keyframes. Short recordings still contain a full keyframe
  interval.
- **RTSPS:** TLS through Apple's Network framework, with an optional
  per-camera setting to allow a self-signed certificate.
- **Privacy:**
  - No accounts, servers or analytics.
  - Usernames, passwords and stream paths are stored in the device-only
    Keychain. Other camera details stay in local app storage that's left out
    of backups.
  - Captures carry the camera's name and `scheme://host:port` only.
  - See [docs/privacy-policy.md](docs/privacy-policy.md).

## Repository layout

```
LICENSE, NOTICE.md         MIT license; third-party and brand notices
docs/                      privacy policy, brand guide, device test plan, notice sources
RtspCams/
  RtspCams.xcodeproj       Xcode project (scheme RtspCams)
  RtspCams/                Swift sources
  Assets.xcassets          app icon, brand colors
  Tests/                   UI tests and fast Swift checks
  Fixtures/                synthetic test videos (sample video, UI tests)
  Scripts/                 check.sh, uitest.sh, build-mobilevlckit.sh
  Licenses/                third-party notices and LGPL-2.1 text bundled in the app
  Vendor/                  MobileVLCKit build (not in Git)
```

## Build

1. Install Xcode with an iOS 17 or later Simulator runtime.
2. Build MobileVLCKit 3.7.5 from VideoLAN's source into `RtspCams/Vendor`
   (several hours, once):

   ```sh
   cd RtspCams
   Scripts/build-mobilevlckit.sh
   ```

   The script builds VideoLAN's release without VLC's GPL-licensed modules
   and checks the result, so the app ships only LGPL and permissively
   licensed code. VideoLAN's prebuilt MobileVLCKit download includes those
   modules: use it only for local experiments, never for a build you
   distribute.

3. Open `RtspCams/RtspCams.xcodeproj`, choose the **RtspCams** scheme and an
   iPhone simulator, then press Cmd-R. A simulator build needs no Apple
   Account.
4. To run on an iPhone, set your own development team and bundle ID in Xcode
   (Signing & Capabilities). Keep those changes out of commits.

The app runs without a camera too: tap **Try Sample Video** on the empty home
screen.

## Tests

```sh
cd RtspCams
Scripts/check.sh                       # geometry, address, policy and storage checks + simulator build
Scripts/uitest.sh testCaptureToPhotos  # selected UI tests (no arguments: whole suite)
RTSPCAMS_SIMULATOR="iPhone 16 Pro Max" Scripts/uitest.sh
```

UI tests run on a simulator, using synthetic videos and an isolated storage
namespace. For checks on a real iPhone, see
[docs/device-testing.md](docs/device-testing.md).

## Responsible use

Only view or record cameras you're authorized to access, and follow local laws
on video and audio recording and consent.

## License

The source code is released under the [MIT License](LICENSE).
- MobileVLCKit (libVLC) is LGPL-2.1, built from VideoLAN's source without
  its GPL-licensed modules by `RtspCams/Scripts/build-mobilevlckit.sh`; the
  libraries inside it keep their own licenses.
- The RTSP Cams name, icon and brand artwork aren't covered by the MIT License.

See [NOTICE.md](NOTICE.md) for details.
