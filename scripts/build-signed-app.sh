#!/usr/bin/env bash
set -euo pipefail

# Dual-mode lightweight signed macOS App builder:
#   Mode 1 (fast / multi-worktree): pass an already-built `omni-duplex-helper` via --helper PATH
#   Mode 2 (build from submodule):  set LLAMA_CPP_OMNI_DIR=/path/to/llama.cpp-omni (pinned rev)
#
# Usage:
#   OMNI_SIGN_IDENTITY="<Apple Development identity>" bash scripts/build-signed-app.sh \
#     [--helper /path/to/omni-duplex-helper] [--out /private/tmp/minicpm-out]

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
OMNI_DIR="$REPO_ROOT/vendor/omni-duplex"
VOICE_WAV="$REPO_ROOT/App/MiniCPM/Resources/default_ref_audio.wav"
HELPER_PATH=""
OUT_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --helper) HELPER_PATH="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        *) printf 'Unknown argument: %s\n' "$1" >&2; exit 2 ;;
    esac
done

if [[ -z ${OMNI_SIGN_IDENTITY:-} ]]; then
    printf 'Set OMNI_SIGN_IDENTITY to your Apple Development signing identity.\n' >&2
    exit 2
fi

if [[ -z "$HELPER_PATH" ]]; then
    if [[ -n ${LLAMA_CPP_OMNI_DIR:-} ]]; then
        BUILD_DIR="$OMNI_DIR/build/native"
        cmake -S "$OMNI_DIR" -B "$BUILD_DIR" -G Ninja \
            -DCMAKE_BUILD_TYPE=Release \
            -DOMNI_LLAMA_CPP_OMNI_SOURCE="$LLAMA_CPP_OMNI_DIR" \
            -DENABLE_COREML=OFF
        cmake --build "$BUILD_DIR" --target omni-duplex-helper --parallel
        HELPER_PATH="$BUILD_DIR/omni-duplex-helper"
    elif [[ -x "$REPO_ROOT/../omni-duplex/build/native/omni-duplex-helper" ]]; then
        HELPER_PATH="$REPO_ROOT/../omni-duplex/build/native/omni-duplex-helper"
    else
        printf 'Pass --helper PATH or set LLAMA_CPP_OMNI_DIR to build omni-duplex-helper.\n' >&2
        exit 2
    fi
fi

[[ -x "$HELPER_PATH" ]] || { printf 'Helper is not executable: %s\n' "$HELPER_PATH" >&2; exit 2; }
[[ -f "$VOICE_WAV" ]] || { printf 'Missing bundled reference WAV: %s\n' "$VOICE_WAV" >&2; exit 2; }

OUT_DIR=${OUT_DIR:-$(mktemp -d /private/tmp/minicpm-macos.XXXXXX)}
mkdir -p "$OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)

xcodebuild -quiet -project "$REPO_ROOT/App/MiniCPM.xcodeproj" -scheme MiniCPM -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$OUT_DIR/DerivedData" \
    CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO build

APP="$OUT_DIR/MiniCPM.app"
rm -rf "$APP"
ditto "$OUT_DIR/DerivedData/Build/Products/Debug/MiniCPM.app" "$APP"
CONTENTS="$APP/Contents"
IDENTIFIER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$CONTENTS/Info.plist")
WORKER_ID="$IDENTIFIER.omni-duplex-helper"

STAGE="$OUT_DIR/HelperStage"
rm -rf "$STAGE"
cmake -DHELPER="$HELPER_PATH" -DSTAGE="$STAGE" -DAPP_HELPER_IDENTIFIER="$WORKER_ID" \
    -P "$OMNI_DIR/cmake/stage-macos-helper.cmake"

cp -R "$STAGE/Helpers" "$CONTENTS/"
ditto "$STAGE/Frameworks" "$CONTENTS/Frameworks"

SIGN=(codesign --force --sign "$OMNI_SIGN_IDENTITY" --timestamp=none)
for lib in "$STAGE/Frameworks/"*.dylib; do
    [[ -L "$lib" ]] || "${SIGN[@]}" "$CONTENTS/Frameworks/${lib##*/}"
done
"${SIGN[@]}" --options runtime --identifier "$WORKER_ID" \
    --entitlements "$OMNI_DIR/macos/Helper/Helper.entitlements" \
    "$CONTENTS/Helpers/omni-duplex-helper"
"${SIGN[@]}" --options runtime \
    --entitlements "$REPO_ROOT/App/MiniCPM.entitlements" \
    "$APP"

codesign --verify --strict --deep "$APP"
printf 'Verified signed macOS App: %s\n' "$APP"
