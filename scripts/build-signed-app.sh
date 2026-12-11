#!/usr/bin/env bash
set -euo pipefail

# Dual-mode lightweight signed macOS App builder:
#   Mode 1 (fast / multi-worktree): pass an already-built `omni-duplex-helper` via --helper PATH
#   Mode 2 (build from submodule):  set LLAMA_CPP_OMNI_DIR=/path/to/llama.cpp-omni (pinned rev)
#
# Usage:
#   OMNI_SIGN_IDENTITY="<Apple Development or Developer ID identity>" bash scripts/build-signed-app.sh \
#     [--helper /path/to/omni-duplex-helper] [--turnbased-helper /path/to/sidelamp-turnbased-helper] \
#     [--out /private/tmp/minicpm-out] [--configuration Debug|Release] [--timestamp|--no-timestamp]

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
OMNI_DIR="$REPO_ROOT/vendor/omni-duplex"
VOICE_WAV="$REPO_ROOT/App/MiniCPM/Resources/default_ref_audio.wav"
APP_ENTITLEMENTS="$REPO_ROOT/App/MiniCPM.entitlements"
HELPER_ENTITLEMENTS="$REPO_ROOT/App/MiniCPMHelper.entitlements"
HELPER_PATH=""
TURNBASED_HELPER_PATH=""
OUT_DIR=""
CONFIGURATION="Debug"
TIMESTAMP_MODE="auto"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --helper) HELPER_PATH="$2"; shift 2 ;;
        --turnbased-helper) TURNBASED_HELPER_PATH="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        --configuration) CONFIGURATION="$2"; shift 2 ;;
        --timestamp) TIMESTAMP_MODE="on"; shift ;;
        --no-timestamp) TIMESTAMP_MODE="off"; shift ;;
        *) printf 'Unknown argument: %s\n' "$1" >&2; exit 2 ;;
    esac
done

case "$CONFIGURATION" in
    Debug|Release) ;;
    *) printf 'Unsupported configuration (expected Debug or Release): %s\n' "$CONFIGURATION" >&2; exit 2 ;;
esac

if [[ -z ${OMNI_SIGN_IDENTITY:-} ]]; then
    printf 'Set OMNI_SIGN_IDENTITY to your Apple Development or Developer ID signing identity.\n' >&2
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
if [[ -n "$TURNBASED_HELPER_PATH" ]]; then
    [[ -x "$TURNBASED_HELPER_PATH" ]] || { printf 'TurnBased helper is not executable: %s\n' "$TURNBASED_HELPER_PATH" >&2; exit 2; }
fi
[[ -f "$VOICE_WAV" ]] || { printf 'Missing bundled reference WAV: %s\n' "$VOICE_WAV" >&2; exit 2; }
[[ -f "$APP_ENTITLEMENTS" ]] || { printf 'Missing app entitlements: %s\n' "$APP_ENTITLEMENTS" >&2; exit 2; }
[[ -f "$HELPER_ENTITLEMENTS" ]] || { printf 'Missing helper entitlements: %s\n' "$HELPER_ENTITLEMENTS" >&2; exit 2; }

OUT_DIR=${OUT_DIR:-$(mktemp -d /private/tmp/minicpm-macos.XXXXXX)}
mkdir -p "$OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)

xcodebuild -quiet -project "$REPO_ROOT/App/MiniCPM.xcodeproj" -scheme MiniCPM -configuration "$CONFIGURATION" \
    -destination 'platform=macOS' -derivedDataPath "$OUT_DIR/DerivedData" \
    CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO build

APP="$OUT_DIR/MiniCPM.app"
rm -rf "$APP"
ditto "$OUT_DIR/DerivedData/Build/Products/$CONFIGURATION/MiniCPM.app" "$APP"
CONTENTS="$APP/Contents"
IDENTIFIER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$CONTENTS/Info.plist")
WORKER_ID="$IDENTIFIER.omni-duplex-helper"

STAGE="$OUT_DIR/HelperStage"
rm -rf "$STAGE"
# Omit -DAPP_HELPER_IDENTIFIER so stage-macos-helper.cmake scrubs rpaths and stages dylibs
# without stamping vendor/omni-duplex/macos/Helper/Helper.entitlements (app-sandbox + inherit).
cmake -DHELPER="$HELPER_PATH" -DSTAGE="$STAGE" \
    -P "$OMNI_DIR/cmake/stage-macos-helper.cmake"

cp -R "$STAGE/Helpers" "$CONTENTS/"
ditto "$STAGE/Frameworks" "$CONTENTS/Frameworks"

if [[ -n "$TURNBASED_HELPER_PATH" ]]; then
    install -m 755 "$TURNBASED_HELPER_PATH" "$CONTENTS/Helpers/sidelamp-turnbased-helper"
    non_system_deps=$(otool -L "$CONTENTS/Helpers/sidelamp-turnbased-helper" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/System/Library/|/usr/lib/|@executable_path/|@loader_path/)' || true)
    if [[ -n "$non_system_deps" ]]; then
        printf 'Unexpected non-system dynamic dependencies in sidelamp-turnbased-helper:\n%s\n' "$non_system_deps" >&2
        exit 1
    fi
fi

if [[ "$TIMESTAMP_MODE" == "on" ]] || [[ "$TIMESTAMP_MODE" == "auto" && "$OMNI_SIGN_IDENTITY" == Developer\ ID\ Application:* ]]; then
    TIMESTAMP_FLAG="--timestamp"
else
    TIMESTAMP_FLAG="--timestamp=none"
fi

SIGN=(codesign --force --sign "$OMNI_SIGN_IDENTITY" "$TIMESTAMP_FLAG")
for lib in "$STAGE/Frameworks/"*.dylib; do
    [[ -L "$lib" ]] || "${SIGN[@]}" "$CONTENTS/Frameworks/${lib##*/}"
done
"${SIGN[@]}" --options runtime --identifier "$WORKER_ID" \
    --entitlements "$HELPER_ENTITLEMENTS" \
    "$CONTENTS/Helpers/omni-duplex-helper"
VERIFY_TARGETS=("$APP" "$CONTENTS/Helpers/omni-duplex-helper")
if [[ -n "$TURNBASED_HELPER_PATH" ]]; then
    TURNBASED_WORKER_ID="$IDENTIFIER.sidelamp-turnbased-helper"
    "${SIGN[@]}" --options runtime --identifier "$TURNBASED_WORKER_ID" \
        --entitlements "$HELPER_ENTITLEMENTS" \
        "$CONTENTS/Helpers/sidelamp-turnbased-helper"
    VERIFY_TARGETS+=("$CONTENTS/Helpers/sidelamp-turnbased-helper")
fi
"${SIGN[@]}" --options runtime \
    --entitlements "$APP_ENTITLEMENTS" \
    "$APP"

codesign --verify --strict --deep "$APP"

for target in "${VERIFY_TARGETS[@]}"; do
    entitlements_xml=$(codesign -d --entitlements - --xml "$target" 2>/dev/null || true)
    if grep -qE 'com\.apple\.security\.(app-sandbox|inherit)' <<<"$entitlements_xml"; then
        printf 'Unexpected sandbox/inherit entitlement detected on: %s\n' "$target" >&2
        exit 1
    fi
done

printf 'Verified signed non-sandbox macOS App (%s): %s\n' "$CONFIGURATION" "$APP"
