# Third-party notices: sources

`RtspCams/Licenses/THIRD-PARTY-NOTICES.txt` lists the software inside the
MobileVLCKit framework that ships with the app, built by
`RtspCams/Scripts/build-mobilevlckit.sh`. This page records where each
entry comes from, so the notices can be updated when MobileVLCKit changes.

## Pinned versions

- **MobileVLCKit 3.7.5:** tag `3.7.5`, commit `a213fd113c5c014556b40765966e77d439f0ddf9`
  (https://code.videolan.org/videolan/VLCKit/-/tree/3.7.5). Its `buildMobileVLCKit.sh` sets
  `TESTEDHASH="6de05adc"` and applies `libvlc/patches/*`.
- **VLC 3.0.24:** tag `3.0.24`, commit `6de05adcbaf2e8b85fe86aad4169393098628119`, plus the VLCKit patches.
  The binary reports `3.0.24-43-g<hash>`; the 43 commits are those patches, which the build applies as local commits, so
  the hash differs from build to build.
- **Libraries:** the versions pinned in VLC 3.0.24 `contrib/src/<library>/rules.mak`, as changed by the VLCKit
  patches: patch 0007 sets live555 2016.10.21 and patch 0025 adds libebur128 1.2.4.
- **Build options:** contribs are built with `--disable-gpl --disable-gnuv3 --disable-gnutls --disable-gpg-error
  --disable-lua`. FFmpeg is built without `--enable-gpl`, `--enable-version3` or `--enable-nonfree`.

License texts come from each library's official release archive. Each archive's SHA-512 matches VLC's
`contrib/src/<library>/SHA512SUMS` (or the checksum in the VLCKit patch for live555 and libebur128). soxr comes
from the GitHub tag archive of the same 0.1.3 release.

## Checking a new MobileVLCKit release

1. Thin the device binary to arm64 (`lipo -thin arm64`).
2. List the VLC modules: `nm` symbols named `vlc_entry__*`, and confirm none of the excluded GPL modules is present.
3. Confirm each library is present from its exported symbols, and read its version from `strings` where the
   binary contains one; otherwise use the `rules.mak` pin.
4. Compare the license header of each VLC module's source with its `vlc_entry__*` name (modules map to sources
   through `modules/**/Makefile.am`).
5. Part 4 of the notices reproduces `build-mobilevlckit.sh`, so the app carries the build instructions for the
   framework it ships. `Scripts/check.sh` fails if the two differ.

## Components

"Binary" means the version string is in the binary; "pin" means the version comes from the checksum-verified
`rules.mak` pin and the library's presence is shown by its symbols.

| # | Component | Version | Version from | License text |
|---|---|---|---|---|
| 1 | MobileVLCKit | 3.7.5 | git tag | VLCKit `COPYING` (LGPL-2.1) |
| 2 | VLC libvlc, libvlccore and 233 modules | 3.0.24 + patches | binary | VLC `COPYING.LIB`, `COPYING`; file headers |
| 3 | FFmpeg (avcodec, avformat, avutil, swscale) | 8.1.2 | binary | `LICENSE.md`, `COPYING.LGPLv2.1` |
| 4 | LIVE555 | 2016.10.21 | binary | `COPYING`, file headers |
| 5 | dav1d | 1.5.4 | binary | `COPYING`, `doc/PATENTS` |
| 6 | libvpx | 1.16.0 | binary | `LICENSE`, `PATENTS` |
| 7 | libaom (decoder only) | 3.15.0 | binary | `LICENSE`, `PATENTS` |
| 8 | FreeType | 2.14.3 | pin | `LICENSE.TXT`, `docs/FTL.TXT` |
| 9 | HarfBuzz | 14.2.1 | binary | `COPYING` |
| 10 | FriBidi | 1.0.12 | binary | `COPYING` (LGPL-2.1) |
| 11 | libass | 0.17.5 | pin | `COPYING` (ISC) |
| 12 | libxml2 | 2.15.3 | binary | `Copyright` |
| 13 | libarchive | 3.8.9 | binary | `COPYING` |
| 14 | libpng | 1.6.58 | binary | `LICENSE` |
| 15 | zlib | 1.3.2 | binary | `LICENSE` |
| 16 | libogg | 1.3.6 | pin | `COPYING` |
| 17 | libvorbis, libvorbisenc | 1.3.7 | binary | `COPYING` |
| 18 | Opus | 1.6.1 | binary | `COPYING` |
| 19 | libtheora | 1.1.1 | binary | `COPYING` |
| 20 | Speex | 1.2.1 | binary | `COPYING` |
| 21 | libFLAC | 1.4.2 | binary | `COPYING.Xiph` |
| 22 | TagLib | 1.13.1 | pin | `COPYING.LGPL` |
| 23 | UTF8-CPP (header-only, used by libebml) | 3.2.5 | pin | `LICENSE` (BSL-1.0) |
| 24 | libebml | 1.4.6 | pin | `LICENSE.LGPL` |
| 25 | libmatroska | 1.7.2 | pin | `LICENSE.LGPL` |
| 26 | libdvbpsi | 1.3.3 | pin | `COPYING` |
| 27 | libmodplug | 0.8.9.0 | pin | `README` (public domain) |
| 28 | Libgcrypt | 1.12.2 | binary | `COPYING.LIB`, `LICENSES` |
| 29 | Libgpg-error | 1.61 | binary | `COPYING.LIB` |
| 30 | libssh2 | 1.11.1 | binary | `COPYING` |
| 31 | libnfs | 6.0.2 | pin | `COPYING`, `LICENCE-BSD.txt` |
| 32 | libsmb2 | 6.1 | pin | `COPYING` |
| 33 | libdsm | 0.4.3 | pin | `COPYING` |
| 34 | GNU Libtasn1 (used by libdsm) | 4.21.0 | pin | `README.md`, file headers |
| 35 | pupnp (libupnp, ixml) | 1.14.31 | pin | `COPYING` |
| 36 | TwoLAME | 0.4.0 | binary | `COPYING` |
| 37 | LAME | 3.100 | binary | `COPYING` (LGPL-2.0) |
| 38 | libsoxr | 0.1.3 | binary | `LICENCE` |
| 39 | mpg123 | 1.33.6 | binary | `COPYING` |
| 40 | libspatialaudio | 0.3.0 | pin | `LICENSE` |
| 41 | libmysofa | 1.2.1 | pin | `LICENSE` |
| 42 | OpenJPEG | 2.5.4 | binary | `LICENSE` |
| 43 | libgsm | 1.0.13 | pin | `COPYRIGHT` |
| 44 | Protocol Buffers (lite runtime) | 3.4.1 | pin | `LICENSE` |
| 45 | libplacebo | 0.2.1 | pin | `LICENSE` |
| 46 | libshout | 2.4.6 | binary | `COPYING` (LGPL-2.0) |
| 47 | libebur128 | 1.2.4 | pin | `COPYING` (MIT) |
| 48 | librist, with bundled Mbed TLS 3.6.6, LZ4 1.10.0 and cJSON 1.7.13 | 0.2.20 | binary | `COPYING`; bundled `LICENSE` files |

Code bundled inside VLC modules and covered in Part 1 of the notices: `opus_header.c`, json-parser, the
Chromecast `cast_channel.proto` (BSD-3), Freeverb, and FFmpeg's IJG-derived DCT.

Not in this build: GnuTLS, nettle, GMP, libswresample, libavfilter, libavdevice, libpostproc and speexdsp.

## License notes

- **No GPL code.** The build leaves out VLC's GPL-2.0 modules (dolby and mono channel mixers, the dummy
  interface, syslog, the RTSP VoD server `misc/rtsp.c`, RTP stream output `stream_out/rtp.c`, rotate, and
  deinterlace, which contains Yadif) and the ZVBI library (its `src/pdc.c` and `src/packet-830.c` are
  GPL-2.0-only); the script fails if any of them is linked. The 233 remaining modules are LGPL-2.1-or-later.
  FFmpeg contains no GPL code in this configuration. FreeType is used under the FTL and Mbed TLS under
  Apache-2.0.
- LAME and libshout are LGPL-2.0-or-later and are used under LGPL-2.1. TagLib (LGPL-2.1 or
  MPL-1.1) is used under LGPL-2.1. mpg123 is LGPL-2.1-only.
- libplacebo 0.2.1 has no copyright line; the notice names "the libplacebo authors". libmodplug is public domain.
- The libgcrypt `LICENSES` file is included in full; on iOS ARM only its OCB notice applies.
- The libaom and libvpx `third_party` code is used only by encoders and tools that aren't built.
