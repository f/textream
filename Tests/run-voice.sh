#!/bin/bash
# Usage: Tests/run-voice.sh [check|package|app]. Without an argument, runs all three.
set -euo pipefail
cd "$(dirname "$0")/.."
src=Textream/Textream/VoiceReplacement
flags=(-parse-as-library -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -target "$(uname -m)-apple-macos15")
library=("$src"/{core,audio,recognition,integration,session}/*.swift)
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

check() {
    plutil -lint Textream/VoiceInfo.plist Textream/Textream.xcodeproj/project.pbxproj
    # The Xcode target compiles every folder as one module.
    xcrun swiftc "${flags[@]}" -module-name Textream -warnings-as-errors -typecheck "$src"/*/*.swift & local typecheck=$!
    local pids=()
    build() {
        local name="$1"; shift
        ( xcrun swiftc "${flags[@]}" "$@" -o "$tmp/$name" && "$tmp/$name" ) & pids+=($!)
    }
    build live-draft "$src/core/DraftEdit.swift" Tests/LiveDraft.swift
    build language-choice "${library[@]}" Tests/LanguageChoiceChecks.swift
    build voice-pipeline "${library[@]}" Tests/VoicePipelineChecks.swift
    build voice-engine "${library[@]}" Tests/VoiceEngineChecks.swift
    for pid in "${pids[@]}" "$typecheck"; do wait "$pid"; done
}

package() {
    swift build --quiet
    # The library must stay usable without an interface.
    if grep -lE 'import (SwiftUI|TextreamVoiceUI)' "${library[@]}"; then echo "The headless library imports UI code." >&2; exit 1; fi
    tool="$(swift build --show-bin-path)/textream-voice"
    "$tool" --set matchThreshold=0.9 --set language=tr-TR --show-config | grep -q '"matchThreshold" : 0.9'
    if "$tool" --set matchThreshold=9 --show-config 2>/dev/null; then exit 1; fi
    if "$tool" --set noSuchOption=1 --show-config 2>/dev/null; then exit 1; fi
    "$tool" --set vocabulary=2026 --set shortcut=null --show-config | grep -q '"vocabulary" : "2026"'
    echo "Swift package and command line options verified"
}

app() {
    # Build into a temporary folder so an installed copy is neither trusted nor replaced.
    VOICE_OUTPUT_DIR="$tmp" Textream/build-voice.sh
    local bundle="$tmp/Textream Voice.app"
    codesign --verify --deep --strict "$bundle"
    local exe="$bundle/Contents/MacOS/TextreamVoice" frameworks
    test -x "$exe"
    frameworks="$(otool -L "$exe")"
    for name in AVFoundation Speech NaturalLanguage Carbon SwiftUI; do grep -q "$name" <<< "$frameworks"; done
    if grep -q CTranscribe <<< "$frameworks"; then exit 1; fi
    [[ "$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")" =~ ^[0-9.]+$ ]]
    [[ "$(plutil -extract TextreamVoiceUI raw "$bundle/Contents/Info.plist")" == true ]]
    echo "Voice app, frameworks and signature verified"
    restores
}

# A failed replacement must leave the previous app in place. Stand-ins replace the compiler
# and make the last move fail.
restores() {
    local bin="$tmp/bin" output="$tmp/restore"
    mkdir -p "$bin" "$output/Textream Voice.app"
    echo previous > "$output/Textream Voice.app/marker"
    printf '#!/bin/bash\ncp /usr/bin/true "${@: -1}"\n' > "$bin/xcrun"
    printf '#!/bin/bash\nif [[ "${@: -1}" == */ ]]; then echo refused > "%s/refused"; exit 1; fi\nexec /bin/mv "$@"\n' "$tmp" > "$bin/mv"
    chmod +x "$bin"/*
    if PATH="$bin:$PATH" SIGNING_IDENTITY=- VOICE_OUTPUT_DIR="$output" Textream/build-voice.sh >/dev/null 2>&1; then exit 1; fi
    test -f "$tmp/refused"
    grep -q previous "$output/Textream Voice.app/marker"
    [[ "$(ls "$output")" == "Textream Voice.app" ]]
    echo "Failed replacement keeps the previous app"
}

if [[ $# -gt 0 ]]; then "$1"; else check; package; app; fi
