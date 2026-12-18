#!/bin/bash
# End-to-end voice pipeline validation on machines without a microphone.
# Injects synthetic speech into the real app's capture path, starts a voice
# session automatically, and reconstructs the pipeline timeline from the
# timings trace: startup latency, first partial, end of injected speech,
# endpoint submission and final flush.
set -e
cd "$(dirname "$0")/.."

TEXT="${1:-scroll down three times}"
AIFF=$(mktemp /tmp/bd-voice-XXXX.aiff)
WAV=$(mktemp /tmp/bd-voice-XXXX.wav)
LOG=$(mktemp /tmp/bd-voice-log-XXXX.log)
say -o "$AIFF" "$TEXT"
afconvert -f WAVE -d LEI16@16000 -c 1 "$AIFF" "$WAV" 2>/dev/null

pkill -f "BlinkDive.app/Contents/MacOS" 2>/dev/null || true
BLINKDIVE_AUDIO_INJECT="$WAV" BLINKDIVE_AUTOVOICE=1 \
    dist/BlinkDive.app/Contents/MacOS/BlinkDive --timings > "$LOG" 2>&1 &
APP_PID=$!
sleep 12
pkill -f "BlinkDive.app/Contents/MacOS" 2>/dev/null || true

python3 - "$LOG" <<'PYEOF'
import sys, re

rows = []
for line in open(sys.argv[1], errors="replace"):
    if "BlinkDive," not in line:
        continue
    parts = line.strip().split(",")
    if len(parts) >= 4 and parts[1] == "event":
        rows.append((parts[2], float(parts[3])))

events = {}
for name, t in rows:
    events.setdefault(name, t)

missing = [k for k in ("audio_injected", "inject_end", "endpoint_quiet") if k not in events]
if missing:
    print(f"PIPELINE INCOMPLETE — missing: {', '.join(missing)}")
    print("raw rows:", rows[:12])
    sys.exit(1)

start = events["audio_injected"]
end = events["inject_end"]
endpoint = events["endpoint_quiet"]
first = events.get("recog_first")
final = events.get("recog_final")

print(f"speech length:            {end - start:.2f}s")
if first:
    print(f"first partial:            {(first - start) * 1000:.0f}ms after injection start")
print(f"endpoint after speech:    {(endpoint - end) * 1000:.0f}ms")
if final:
    print(f"final flush after submit: {(final - endpoint) * 1000:.0f}ms")
print()
print("reference: freefall v0.3.0 scroll action p50 is 875ms after speech end")
print(f"this pipeline submitted   {(endpoint - end) * 1000:.0f}ms after speech end")
PYEOF
rm -f "$AIFF" "$WAV" "$LOG"
