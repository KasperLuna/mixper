#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "usage: $0 <ffmpeg-source-dir> <out-dir>" >&2
  exit 64
}

die() {
  echo "error: $*" >&2
  exit 1
}

[ "$#" -eq 2 ] || usage

[ -d "$1" ] || die "source directory not found: $1"
SRC_DIR="$(cd "$1" && pwd)"
mkdir -p "$2"
OUT_DIR="$(cd "$2" && pwd)"

LAME_VERSION="3.100"
LAME_URL="https://downloads.sourceforge.net/project/lame/lame/${LAME_VERSION}/lame-${LAME_VERSION}.tar.gz"
LAME_SHA256="ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e"
LAME_SOURCE_URL="https://downloads.sourceforge.net/project/lame/lame/${LAME_VERSION}/lame-${LAME_VERSION}.tar.gz"

if [ -z "${FFMPEG_VERSION:-}" ] && [ -f "$SRC_DIR/RELEASE" ]; then
  FFMPEG_VERSION="$(tr -d '[:space:]' < "$SRC_DIR/RELEASE")"
fi
[ -n "${FFMPEG_VERSION:-}" ] || die "FFmpeg version unknown: set FFMPEG_VERSION or provide source-dir/RELEASE"
FFMPEG_VERSION="$(printf '%s' "$FFMPEG_VERSION" | tr -d '[:space:]')"

REPO_SLUG="${GITHUB_REPOSITORY:-KasperLuna/mixper}"
REF_NAME="${GITHUB_REF_NAME:-master}"
FFMPEG_TARBALL_URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"
FFMPEG_TAG="n${FFMPEG_VERSION}"
FFMPEG_TAG_URL="https://github.com/FFmpeg/FFmpeg/tree/${FFMPEG_TAG}"
FFMPEG_LICENSE_URL="https://ffmpeg.org/legal.html"
BUILD_SCRIPT_URL="https://github.com/${REPO_SLUG}/blob/${REF_NAME}/scripts/build-ffmpeg-universal.sh"

[ -f "$SRC_DIR/COPYING.LGPLv2.1" ] || die "missing $SRC_DIR/COPYING.LGPLv2.1"
[ -f "$SRC_DIR/LICENSE.md" ] || die "missing $SRC_DIR/LICENSE.md"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ffmpeg-universal.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
  arm64) BUILD_TRIPLE="aarch64-apple-darwin" ;;
  x86_64) BUILD_TRIPLE="x86_64-apple-darwin" ;;
  *) die "unsupported host architecture: $HOST_ARCH" ;;
esac

echo "Downloading libmp3lame ${LAME_VERSION} from ${LAME_URL}"
curl -fsSL --retry 3 --retry-delay 5 -o "$WORK_DIR/lame.tar.gz" "$LAME_URL"
LAME_ACTUAL_SHA256="$(shasum -a 256 "$WORK_DIR/lame.tar.gz" | awk '{print $1}')"
[ "$LAME_ACTUAL_SHA256" = "$LAME_SHA256" ] || die "libmp3lame tarball checksum mismatch: expected $LAME_SHA256, got $LAME_ACTUAL_SHA256"
tar -xzf "$WORK_DIR/lame.tar.gz" -C "$WORK_DIR"

for arch in arm64 x86_64; do
  case "$arch" in
    arm64) TARGET_TRIPLE="aarch64-apple-darwin" ;;
    x86_64) TARGET_TRIPLE="x86_64-apple-darwin" ;;
  esac

  LAME_PREFIX="$WORK_DIR/lame-install-${arch}"
  LAME_BUILD="$WORK_DIR/lame-build-${arch}"
  mkdir -p "$LAME_BUILD"
  cp -R "$WORK_DIR/lame-${LAME_VERSION}" "$LAME_BUILD/lame-${LAME_VERSION}"

  echo "Building libmp3lame for ${arch}"
  lame_configure_args=(
    --prefix="$LAME_PREFIX"
    --disable-shared
    --enable-static
    --disable-frontend
    --disable-decoder
  )
  if [ "$arch" != "$HOST_ARCH" ]; then
    lame_configure_args+=(--host="$TARGET_TRIPLE" --build="$BUILD_TRIPLE")
  fi
  (
    cd "$LAME_BUILD/lame-${LAME_VERSION}"
    CC="clang -arch ${arch}" \
    CFLAGS="-O2 -arch ${arch}" \
    LDFLAGS="-arch ${arch}" \
      ./configure "${lame_configure_args[@]}"
    make -j"$JOBS"
    make install
  ) || die "libmp3lame ${arch} build failed"
  [ -f "$LAME_PREFIX/lib/libmp3lame.a" ] || die "missing $LAME_PREFIX/lib/libmp3lame.a"
  [ -f "$LAME_PREFIX/include/lame/lame.h" ] || die "missing $LAME_PREFIX/include/lame/lame.h"

  FFMPEG_BUILD="$WORK_DIR/ffmpeg-build-${arch}"
  mkdir -p "$FFMPEG_BUILD"
  echo "Configuring and building ffmpeg/ffprobe for ${arch}"
  ffmpeg_configure_args=(
    --prefix="$WORK_DIR/ffmpeg-install-${arch}"
    --target-os=darwin
    --arch="$arch"
    --cc="clang -arch ${arch}"
    --disable-gpl
    --disable-nonfree
    --disable-version3
    --disable-shared
    --enable-static
    --disable-doc
    --disable-autodetect
    --enable-zlib
    --enable-libmp3lame
    --extra-cflags="-arch ${arch} -I${LAME_PREFIX}/include"
    --extra-ldflags="-arch ${arch} -L${LAME_PREFIX}/lib"
  )
  if [ "$arch" = "x86_64" ]; then
    ffmpeg_configure_args+=(--disable-x86asm)
  fi
  (
    cd "$FFMPEG_BUILD"
    PKG_CONFIG_LIBDIR="${LAME_PREFIX}/lib/pkgconfig" \
    PKG_CONFIG_PATH="${LAME_PREFIX}/lib/pkgconfig" \
    "$SRC_DIR/configure" "${ffmpeg_configure_args[@]}"
    make -j"$JOBS" ffmpeg
    make -j"$JOBS" ffprobe
  ) || die "ffmpeg ${arch} configure/build failed"
  [ -x "$FFMPEG_BUILD/ffmpeg" ] || die "missing built ffmpeg for ${arch}"
  [ -x "$FFMPEG_BUILD/ffprobe" ] || die "missing built ffprobe for ${arch}"
done

echo "Creating universal binaries with lipo"
lipo -create \
  "$WORK_DIR/ffmpeg-build-arm64/ffmpeg" \
  "$WORK_DIR/ffmpeg-build-x86_64/ffmpeg" \
  -output "$OUT_DIR/ffmpeg"
lipo -create \
  "$WORK_DIR/ffmpeg-build-arm64/ffprobe" \
  "$WORK_DIR/ffmpeg-build-x86_64/ffprobe" \
  -output "$OUT_DIR/ffprobe"
chmod 0755 "$OUT_DIR/ffmpeg" "$OUT_DIR/ffprobe"

for bin in ffmpeg ffprobe; do
  archs="$(lipo -archs "$OUT_DIR/$bin")"
  case " $archs " in
    *" arm64 "*) ;;
    *) die "$bin is missing arm64 slice (found: $archs)" ;;
  esac
  case " $archs " in
    *" x86_64 "*) ;;
    *) die "$bin is missing x86_64 slice (found: $archs)" ;;
  esac
done

{
  cat "$SRC_DIR/COPYING.LGPLv2.1"
  printf '\n\n'
  cat "$SRC_DIR/LICENSE.md"
} > "$OUT_DIR/LICENSE-FFMPEG.txt"

cat > "$OUT_DIR/SOURCE-OFFER.txt" <<EOF
FFmpeg LGPL corresponding source offer
======================================

This archive contains universal macOS (arm64 + x86_64) builds of FFmpeg
version ${FFMPEG_VERSION}, configured LGPL-only with:

  --disable-gpl --disable-nonfree --disable-version3 --disable-shared
  --enable-static --disable-doc --enable-libmp3lame

FFmpeg source:
  Release tarball: ${FFMPEG_TARBALL_URL}
  Source tag:      ${FFMPEG_TAG} (${FFMPEG_TAG_URL})

Build script (exact build flags and steps):
  ${BUILD_SCRIPT_URL}

FFmpeg license page:
  ${FFMPEG_LICENSE_URL}

FFmpeg is licensed under the GNU Lesser General Public License version 2.1
or later. The full license text and FFmpeg license notice are included in
LICENSE-FFMPEG.txt in this archive.

This build also statically links libmp3lame ${LAME_VERSION} (LGPL-2.1+):
  Source tarball: ${LAME_SOURCE_URL}

Corresponding source for FFmpeg is available from the URLs above. Written
offer: source is also available from the repository that publishes this
release (https://github.com/${REPO_SLUG}).
EOF

echo "Universal binaries written to ${OUT_DIR}"
lipo -archs "$OUT_DIR/ffmpeg"
lipo -archs "$OUT_DIR/ffprobe"
