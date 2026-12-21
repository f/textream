#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
output="${VOICE_OUTPUT_DIR:-$PWD/build}"
mkdir -p build "$output"
tmp="$(mktemp -d "$PWD/build/voice.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
app="$tmp/Textream Voice.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$tmp/AppIcon.iconset"
xcrun swiftc -parse-as-library -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-macos15" -O -whole-module-optimization \
    Textream/VoiceReplacement/*/*.swift -o "$contents/MacOS/TextreamVoice"
cp Textream/Assets.xcassets/AppIcon.appiconset/*.png "$tmp/AppIcon.iconset/"
iconutil -c icns "$tmp/AppIcon.iconset" -o "$contents/Resources/AppIcon.icns"
cp Textream/PrivacyInfo.xcprivacy "$contents/Resources/"
cp VoiceInfo.plist "$contents/Info.plist"
identity="${SIGNING_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    # A stable local signing identity helps macOS recognize subsequent builds.
    identity="$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {n++; key=$2} END {if (n==1) print key}')"
fi
codesign --force --sign "${identity:--}" "$app"
codesign --verify --deep --strict "$app"
if [[ -d "$output/Textream Voice.app" ]]; then
    if pgrep -f "$output/Textream Voice.app/Contents/MacOS/TextreamVoice" >/dev/null; then
        echo "Quit Textream Voice before rebuilding." >&2
        exit 1
    fi
    mv "$output/Textream Voice.app" "$tmp/previous.app"
fi
mv "$app" "$output/"
echo "$output/Textream Voice.app"
