#!/bin/bash
# Usage: Tests/run-speaker-accuracy.sh [measure|strangers|overlap|envelope|train] [threshold]
# Uses macOS voices, so the rates compare methods. They do not predict rates for real people.
set -euo pipefail
cd "$(dirname "$0")/.."
src=Textream/Textream/VoiceReplacement
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/voices"
a="Yesterday I walked along the river with my brother and we talked about the plans for the summer. He wants to buy a small boat, but I think a good tent would be cheaper and more useful for all of us."
b="Please open the report and check the numbers on page four. The team expects an answer before lunch. If anything looks wrong, call me directly, because the customer is waiting and we should not lose more time."
us="(English (US))"
running=0
for voice in Daniel Karen Moira Samantha Tessa Rishi Aman Tara Fred Kathy Ralph Junior Albert Yelda \
    "Eddy $us" "Flo $us" "Grandma $us" "Grandpa $us" "Reed $us" "Rocko $us" "Sandy $us" "Shelley $us"; do
    (
        name="$(tr '[:upper:]' '[:lower:]' <<< "${voice%% *}")"
        say -v "$voice" -o "$tmp/voices/$name.A.wav" --data-format=LEI16@16000 "$a"
        say -v "$voice" -o "$tmp/voices/$name.B.wav" --data-format=LEI16@16000 "$b"
    ) &
    running=$((running + 1))
    if ((running % 8 == 0)); then wait; fi
done
wait
library=("$src"/{core,audio,recognition,integration,session}/*.swift)
xcrun swiftc -O -parse-as-library -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-macos15" "${library[@]}" Tests/SpeakerAccuracy.swift -o "$tmp/accuracy"
mode="${1:-measure}"
if [[ "$mode" == train ]]; then
    "$tmp/accuracy" train "$tmp/voices" > "$tmp/background.swift"
    mv "$tmp/background.swift" "$src/recognition/SpeakerBackground.swift"
else
    "$tmp/accuracy" "$mode" "$tmp/voices" "${2:-}"
fi
