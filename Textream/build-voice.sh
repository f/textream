#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
output="${VOICE_OUTPUT_DIR:-$PWD/build}"
mkdir -p "$output"
# In the output folder, so replacing the app only renames folders on one volume.
tmp="$(mktemp -d "$output/voice.XXXXXX")"
cleanup() {
    # Put the previous app back if the new one did not take its place.
    if [[ -d "$tmp/previous.app" && ! -e "$output/Textream Voice.app" ]] && ! mv "$tmp/previous.app" "$output/Textream Voice.app"; then
        echo "The previous app is in $tmp/previous.app" >&2
        return
    fi
    rm -rf "${tmp:?}"
}
trap cleanup EXIT
app="$tmp/Textream Voice.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$tmp/AppIcon.iconset"
# One module, like the Xcode target. Package.swift builds the same folders as a library.
xcrun swiftc -module-name Textream -parse-as-library -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-macos15" -O -whole-module-optimization \
    Textream/VoiceReplacement/*/*.swift -o "$contents/MacOS/TextreamVoice"
cp Textream/Assets.xcassets/AppIcon.appiconset/*.png "$tmp/AppIcon.iconset/"
iconutil -c icns "$tmp/AppIcon.iconset" -o "$contents/Resources/AppIcon.icns"
cp Textream/PrivacyInfo.xcprivacy "$contents/Resources/"
cp VoiceInfo.plist "$contents/Info.plist"
# Xcode expands these from the project, so read the macOS target's values here too.
setting() { sed -n '/446966C32F37E47400AF141F .* = {/,/name = Release;/s/.*'"$1"' = \(.*\);/\1/p' Textream.xcodeproj/project.pbxproj; }
plutil -replace CFBundleShortVersionString -string "$(setting MARKETING_VERSION)" "$contents/Info.plist"
plutil -replace CFBundleVersion -string "$(setting CURRENT_PROJECT_VERSION)" "$contents/Info.plist"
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
