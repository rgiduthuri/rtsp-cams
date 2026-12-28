# Notices

## RTSP Cams

Copyright (c) 2026 Radhakrishna Giduthuri. The source code is licensed under
the MIT License (see [LICENSE](LICENSE)).

The "RTSP Cams" name, the app icon and the brand artwork (`docs/brand/` and the
`AppIcon` and `BrandMark` images in `RtspCams/Assets.xcassets`) are not covered
by the MIT License. All rights reserved. If you publish a modified app, use your
own name and icon.

## Third-party software

### MobileVLCKit 3.7.5 (libVLC 3.0.24)

- Copyright (C) VideoLAN and VLC authors, and the authors of the libraries it
  contains.
- MobileVLCKit and libVLC are licensed under the GNU Lesser General Public
  License v2.1 or later ([RtspCams/Licenses/LGPL-2.1.txt](RtspCams/Licenses/LGPL-2.1.txt)).
  The framework also statically contains 46 third-party libraries under their
  own licenses (LGPL, BSD, MIT, zlib, FreeType, Apache 2.0 and others). All of
  them, with their copyright notices and license texts, are listed in
  [RtspCams/Licenses/THIRD-PARTY-NOTICES.txt](RtspCams/Licenses/THIRD-PARTY-NOTICES.txt),
  which is bundled with the app (Settings › About › Acknowledgements).
- Not included in this repository: it is built from VideoLAN's source by
  [RtspCams/Scripts/build-mobilevlckit.sh](RtspCams/Scripts/build-mobilevlckit.sh),
  which leaves out VLC's GPL-licensed modules (dolby, mono, dummy, syslog,
  vod_rtsp, stream_out_rtp, rotate, deinterlace) and the ZVBI library, and is
  embedded as a dynamic framework. The bundled notices reproduce the script in
  full (Part 4).
- Exact source: VLCKit 3.7.5
  (https://code.videolan.org/videolan/VLCKit/-/tree/3.7.5) and VLC 3.0.24 at
  commit 6de05adcbaf2e8b85fe86aad4169393098628119
  (https://code.videolan.org/videolan/vlc/-/commit/6de05adcbaf2e8b85fe86aad4169393098628119),
  with the library versions pinned by VLC's `contrib` sources.

### Test videos

The clips in `RtspCams/Fixtures/` are synthetic test patterns generated with
FFmpeg for this project and are covered by the MIT License.
