#!/usr/bin/env bash
# 建置 PJSIP（pjproject）為 iOS 靜態函式庫，並打包成 Vendor/pjsip.xcframework。
#
# 產出：
#   Vendor/pjsip.xcframework
#     ├─ ios-arm64/                 實機（arm64）
#     └─ ios-arm64_x86_64-simulator/ 模擬器（Apple Silicon arm64 + Intel x86_64）
#
# 用法：
#   ./scripts/build-pjsip.sh            # 使用固定版本 PJ_VERSION
#   PJ_VERSION=2.18 ./scripts/build-pjsip.sh   # 改用其他版本
#
# 需求：Xcode（含 iOS 與 iOS Simulator SDK）、curl、tar。不需要 OpenSSL（TLS 暫不支援）。
set -euo pipefail

# 固定版本：避免每次建置抓到不同的 pjproject。
PJ_VERSION="${PJ_VERSION:-2.17}"
MIN_IOS_VERSION="17.0"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/Vendor"
# PJSIP 原始碼壓縮檔四個平台共用（shared/vendor）
SRC_DIR="$(cd "$ROOT/.." && pwd)/shared/vendor"
BUILD_DIR="$VENDOR/build"
OUTPUT="$VENDOR/pjsip.xcframework"
TARBALL="$SRC_DIR/pjproject-$PJ_VERSION.tar.gz"
JOBS="$(sysctl -n hw.ncpu)"
XCODE_DEV="$(xcode-select -p)"

# 只保留舊版 Asterisk（chan_sip）需要的編碼：PCMU/PCMA（G.711）、G.722、GSM。
# 關閉視訊、SRTP、TLS、pjsua2（C++）以及其他用不到的編碼與第三方函式庫。
CONFIGURE_OPTS=(
  --disable-video --disable-ssl --disable-libsrtp --disable-pjsua2
  --disable-openh264 --disable-libyuv --disable-vpx --disable-ffmpeg --disable-sdl
  --disable-libwebrtc --disable-opencore-amr --disable-silk --disable-opus
  --disable-bcg729 --disable-lyra --disable-upnp
  --disable-speex-codec --disable-ilbc-codec --disable-l16-codec --disable-g7221-codec
)

log() { printf '\n==> %s\n' "$*"; }

download() {
  mkdir -p "$SRC_DIR"
  if [[ ! -f "$TARBALL" ]]; then
    log "下載 pjproject $PJ_VERSION"
    curl -fL --retry 3 -o "$TARBALL.part" \
      "https://github.com/pjsip/pjproject/archive/refs/tags/$PJ_VERSION.tar.gz"
    mv "$TARBALL.part" "$TARBALL"
  fi
}

write_config_site() {
  cat > "$1/pjlib/include/pj/config_site.h" <<'EOF'
/* 由 scripts/build-pjsip.sh 產生，請勿手動修改。 */
#define PJ_CONFIG_IPHONE                    1
#define PJ_HAS_FLOATING_POINT               1

/* 音訊：使用 iOS 原生 CoreAudio（內建 VPIO 回音消除） */
#define PJMEDIA_AUDIO_DEV_HAS_PORTAUDIO     0
#define PJMEDIA_AUDIO_DEV_HAS_WMME          0
#define PJMEDIA_AUDIO_DEV_HAS_COREAUDIO     1
#define PJMEDIA_HAS_SPEEX_AEC               0

/* 只做語音；不支援視訊與 SRTP（舊 Asterisk chan_sip 不需要） */
#define PJMEDIA_HAS_VIDEO                   0
#define PJMEDIA_HAS_SRTP                    0
EOF
}

# build_one <名稱> <平台：iPhoneOS|iPhoneSimulator> <arch> <最低版本旗標>
build_one() {
  local name="$1" platform="$2" arch="$3" min_flag="$4"
  local dir="$BUILD_DIR/$name"
  log "建置 $name（$platform / $arch）"
  rm -rf "$dir"
  mkdir -p "$dir"
  tar xzf "$TARBALL" -C "$dir" --strip-components=1
  write_config_site "$dir"
  (
    cd "$dir"
    export DEVPATH="$XCODE_DEV/Platforms/$platform.platform/Developer"
    export ARCH="-arch $arch"
    export MIN_IOS="$min_flag"
    ./configure-iphone "${CONFIGURE_OPTS[@]}" > "$dir/configure.log" 2>&1 \
      || { tail -40 "$dir/configure.log"; exit 1; }
    make dep > "$dir/make-dep.log" 2>&1 || { tail -40 "$dir/make-dep.log"; exit 1; }
    make lib -j"$JOBS" > "$dir/make.log" 2>&1 || { tail -60 "$dir/make.log"; exit 1; }
  )
  # 把各子專案的 .a 合併成一個靜態函式庫
  local libs=()
  while IFS= read -r f; do libs+=("$f"); done < <(
    find "$dir/pjlib/lib" "$dir/pjlib-util/lib" "$dir/pjnath/lib" \
         "$dir/pjmedia/lib" "$dir/pjsip/lib" "$dir/third_party/lib" -name '*.a' | sort)
  xcrun libtool -static -no_warning_for_no_symbols -o "$dir/libpjsip.a" "${libs[@]}"
}

copy_headers() {
  local from="$1" to="$2"
  rm -rf "$to"
  mkdir -p "$to"
  for sub in pjlib pjlib-util pjnath pjmedia pjsip; do
    cp -R "$from/$sub/include/." "$to/"
  done
  # 只需要 C 標頭檔
  find "$to" -type f ! -name '*.h' ! -name '*.hpp' -delete
}

download

build_one ios-arm64        iPhoneOS        arm64  "-miphoneos-version-min=$MIN_IOS_VERSION"
build_one sim-arm64        iPhoneSimulator arm64  "-mios-simulator-version-min=$MIN_IOS_VERSION"
build_one sim-x86_64       iPhoneSimulator x86_64 "-mios-simulator-version-min=$MIN_IOS_VERSION"

log "合併模擬器架構（arm64 + x86_64）"
mkdir -p "$BUILD_DIR/sim-universal"
xcrun lipo -create "$BUILD_DIR/sim-arm64/libpjsip.a" "$BUILD_DIR/sim-x86_64/libpjsip.a" \
  -output "$BUILD_DIR/sim-universal/libpjsip.a"

log "整理標頭檔"
copy_headers "$BUILD_DIR/ios-arm64" "$BUILD_DIR/headers-ios"
copy_headers "$BUILD_DIR/sim-arm64" "$BUILD_DIR/headers-sim"

log "產生 $OUTPUT"
rm -rf "$OUTPUT"
xcodebuild -create-xcframework \
  -library "$BUILD_DIR/ios-arm64/libpjsip.a"     -headers "$BUILD_DIR/headers-ios" \
  -library "$BUILD_DIR/sim-universal/libpjsip.a" -headers "$BUILD_DIR/headers-sim" \
  -output "$OUTPUT"

log "完成：$OUTPUT（pjproject $PJ_VERSION）"
