#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
src=Textream/Textream/VoiceReplacement
app="Textream/build/Textream Voice.app"
plutil -lint Textream/VoiceInfo.plist Textream/Textream.xcodeproj/project.pbxproj
xcrun swiftc -parse-as-library -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-macos15" -warnings-as-errors -typecheck "$src"/*/*.swift
if [[ ! -d "$app" ]]; then Textream/build-voice.sh; fi
codesign --verify --deep --strict "$app"
exe="$app/Contents/MacOS/TextreamVoice"
test -x "$exe"
frameworks="$(otool -L "$exe")"
for name in AVFoundation Speech NaturalLanguage Carbon; do
    grep -q "$name" <<< "$frameworks"
done
if grep -q CTranscribe <<< "$frameworks"; then exit 1; fi
echo "Voice target, frameworks and signature verified"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -parse-as-library -default-isolation MainActor "$src/core/DraftEdit.swift" Tests/LiveDraft.swift -o "$tmp/live-draft"
"$tmp/live-draft"
xcrun swiftc -parse-as-library -default-isolation MainActor "$src/core/LanguageChoice.swift" "$src/core/VoiceTypes.swift" \
    Tests/LanguageChoiceChecks.swift -o "$tmp/language-choice"
"$tmp/language-choice"
xcrun swiftc -parse-as-library -default-isolation MainActor "$src/core/VoiceTypes.swift" \
    "$src/recognition/CepstralModel.swift" "$src/recognition/VoicePipeline.swift" \
    Tests/VoicePipelineChecks.swift -o "$tmp/voice-pipeline"
"$tmp/voice-pipeline"
