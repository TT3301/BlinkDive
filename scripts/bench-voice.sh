#!/bin/bash
# Reproducible voice recognition benchmark.
# Generates synthetic speech locally, measures where in the audio the correct
# transcript first appears, and prints one row per utterance.
set -e
cd "$(dirname "$0")/.."
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ]; then
    SDK_CANDIDATE="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -n 1 || true)"
    if [ -n "$SDK_CANDIDATE" ]; then
        export SDKROOT="$SDK_CANDIDATE"
    fi
fi

BIN=.build/benchvoice
if [ ! -x "$BIN" ] || [ bench/voice/main.swift -nt "$BIN" ] || [ Sources/BlinkDive/EarlybirdEngine.swift -nt "$BIN" ]; then
    mkdir -p .build
    echo "compiling benchmark (one time, takes a few minutes with -O)..."
    swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK \
        Sources/BlinkDive/EarlybirdEngine.swift bench/voice/main.swift \
        -o "$BIN" 2>&1 | grep -v warning || true
fi

run_case() {
    local text="$1"
    local wav
    wav=$(mktemp /tmp/benchvoice-XXXX.wav)
    local aiff
    aiff=$(mktemp /tmp/benchvoice-XXXX.aiff)
    say -o "$aiff" "$text"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$aiff" "$wav" 2>/dev/null
    echo "== \"$text\""
    "$BIN" "$wav" "$text" Resources/Earlybird
    rm -f "$wav" "$aiff"
}

run_case "scroll down three times"

# Voice robustness: the same command across synthesizer voices. Fred's robotic
# timbre is the known hard case — correct text but confidence below the 0.5
# review gate, which is the designed tradeoff (review beats a wrong action).
for voice in Samantha Alex Fred Karen; do
    aiff=$(mktemp /tmp/benchvoice-XXXX.aiff)
    wav=$(mktemp /tmp/benchvoice-XXXX.wav)
    say -v "$voice" -o "$aiff" "scroll down three times" 2>/dev/null
    afconvert -f WAVE -d LEI16@16000 -c 1 "$aiff" "$wav" 2>/dev/null
    echo "== voice $voice: scroll down three times"
    "$BIN" "$wav" "scroll down three times" Resources/Earlybird
    rm -f "$wav" "$aiff"
done
run_case "click settings"
run_case "click save then type meeting notes in the search field and press return"
