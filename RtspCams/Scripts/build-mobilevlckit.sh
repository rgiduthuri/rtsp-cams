#!/bin/sh
# Copyright (c) 2026 Radhakrishna Giduthuri
# SPDX-License-Identifier: MIT
#
# Builds MobileVLCKit 3.7.5 from VideoLAN's source without the VLC modules
# and libraries that are GPL-licensed, so the framework RTSP Cams ships is
# LGPL-2.1 (and permissively licensed libraries) only. The result replaces
# Vendor/MobileVLCKit-binary/MobileVLCKit.xcframework.
#
# Changes to VideoLAN's build (buildMobileVLCKit.sh), nothing else:
#   - ZVBI (teletext; contains GPL-2.0-only files) is not built.
#   - These GPL-2.0 plugins are removed before linking: dolby_surround_decoder
#     and mono (audio channel mixers), dummy (control interface), syslog
#     (logger), vod_rtsp (RTSP VoD server), stream_out_rtp (RTP streaming
#     output), rotate and deinterlace (video filters).
#   - The minimum iOS version is 17.0, matching the app.
#   - GNU make 4.4.1 is used instead of macOS's make 3.81, whose parallel-job
#     protocol breaks with the ninja that VLC's build tools provide.
#
# Usage: Scripts/build-mobilevlckit.sh    (several hours; needs network and
# Xcode command-line tools. Work files go to Vendor/build, which Git ignores.)
set -eu

VLCKIT_TAG=3.7.5
VLCKIT_COMMIT=a213fd113c5c014556b40765966e77d439f0ddf9
GPL_PLUGINS="dolby_surround_decoder mono dummy syslog vod_rtsp stream_out_rtp rotate deinterlace zvbi"
GPL_MODULES="audio_filter_channel_mixer_dolby audio_filter_channel_mixer_mono control_dummy logger_syslog misc_rtsp stream_out_libstream_out_rtp video_filter_rotate video_filter_deinterlace_libdeinterlace codec_libzvbi"

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$ROOT/Vendor/build
SRC=$WORK/VLCKit
OUT=$ROOT/Vendor/MobileVLCKit-binary

mkdir -p "$WORK"

# GNU make 4.4.1 from the official release, checked against its published SHA-256.
GMAKE=$WORK/gnumake
if [ ! -x "$GMAKE/bin/make" ]; then
    (
        cd "$WORK"
        curl -fsSL -o make-4.4.1.tar.gz https://ftp.gnu.org/gnu/make/make-4.4.1.tar.gz
        echo "dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3  make-4.4.1.tar.gz" | shasum -a 256 -c -
        rm -rf make-4.4.1 && tar -xzf make-4.4.1.tar.gz
        cd make-4.4.1 && ./configure --prefix="$GMAKE" --disable-nls >/dev/null && /usr/bin/make -j4 >/dev/null && /usr/bin/make install >/dev/null
    )
fi

if [ ! -d "$SRC/.git" ]; then
    git clone --depth 1 --branch "$VLCKIT_TAG" https://code.videolan.org/videolan/VLCKit.git "$SRC"
fi
cd "$SRC"
[ "$(git rev-parse HEAD)" = "$VLCKIT_COMMIT" ] || { echo "VLCKit is not at $VLCKIT_TAG ($VLCKIT_COMMIT)"; exit 1; }
git checkout -- buildMobileVLCKit.sh

# Apply the changes listed above to VideoLAN's build script.
perl -0pi -e '
    s/\n        --enable-zvbi \\\n/\n        --disable-zvbi \\\n/ or die "zvbi contrib option not found\n";
    s/SCARYFLAG="--enable-dvbpsi --enable-avcodec"/SCARYFLAG="--enable-dvbpsi --enable-avcodec --disable-zvbi"/ or die "configure flags not found\n";
    s/\nSDK_MIN=9\.0\n/\nSDK_MIN=17.0\n/ or die "SDK_MIN not found\n";
    s{\nexport PATH="\$python3Path:}{\nexport PATH="'"$GMAKE"'/bin:\$python3Path:} or die "PATH not found\n";
    s/(\n    echo \$\{blacklist\}\n)/\n    for i in '"$GPL_PLUGINS"'; do\n        find \${PREFIX}\/lib\/vlc\/plugins -name "lib\${i}_plugin.a" -type f -exec rm \x27{}\x27 \\;\n    done\n$1/ or die "module blacklist not found\n";
' buildMobileVLCKit.sh

# git am inside the build needs an identity; use a local, anonymous one.
git config user.name >/dev/null || git config user.name "build"
git config user.email >/dev/null || git config user.email "build@localhost"
if [ -d libvlc/vlc/.git ]; then
    git -C libvlc/vlc config user.name >/dev/null || git -C libvlc/vlc config user.name "build"
    git -C libvlc/vlc config user.email >/dev/null || git -C libvlc/vlc config user.email "build@localhost"
fi

./buildMobileVLCKit.sh -f

FRAMEWORK=$SRC/build/MobileVLCKit.xcframework
# Verify: none of the GPL modules or ZVBI is linked into any slice.
for binary in "$FRAMEWORK"/*/MobileVLCKit.framework/MobileVLCKit; do
    entries=$(nm -arch all "$binary" 2>/dev/null | grep -o "vlc_entry__[A-Za-z0-9_]*" | sed 's/^vlc_entry__//; s/__.*//' | sort -u)
    for module in $GPL_MODULES; do
        if echo "$entries" | grep -qx "$module"; then echo "GPL module $module is still in $binary"; exit 1; fi
    done
    if nm -arch all "$binary" 2>/dev/null | grep -q "_vbi_decode"; then echo "ZVBI is still in $binary"; exit 1; fi
    echo "$(echo "$entries" | wc -l | tr -d ' ') modules, no GPL modules: $binary"
done

rm -rf "$OUT/MobileVLCKit.xcframework"
mkdir -p "$OUT"
cp -R "$FRAMEWORK" "$OUT/"
echo "Installed $OUT/MobileVLCKit.xcframework"
