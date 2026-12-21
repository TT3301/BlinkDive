#!/bin/bash
# End-to-end voice pipeline validation on machines without a microphone.
# Injects synthetic speech into the real app's capture path, starts a voice
# session automatically, and reconstructs the pipeline timeline from the
# timings trace: startup latency, first partial, end of injected speech,
# endpoint submission and final flush.
set -e
cd "$(dirname "$0")/.."

TEXT="${1:-scroll down three times}"
MODE="${2:-clean}"
AIFF=$(mktemp /tmp/bd-voice.XXXXXX).aiff
WAV=$(mktemp /tmp/bd-voice.XXXXXX).wav
LOG=$(mktemp /tmp/bd-voice-log.XXXXXX).log
say -o "$AIFF" "$TEXT"
afconvert -f WAVE -d LEI16@16000 -c 1 "$AIFF" "$WAV" 2>/dev/null
NOISE_SECONDS=0
if [ "$MODE" = "rotation" ]; then
    # Two commands back to back with a silence gap: both must fire. Uses
    # confirm-off because the leading path is what this mode exercises.
    defaults write org.blinkdive.app RunDirectCommands -bool true
    AIFF2=$(mktemp /tmp/bd-voice2.XXXXXX).aiff
    WAV2=$(mktemp /tmp/bd-voice2.XXXXXX).wav
    say -o "$AIFF2" "scroll up"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$AIFF2" "$WAV2" 2>/dev/null
    CLEAN_WAV="$WAV"
    WAV=$(mktemp /tmp/bd-voice-rot.XXXXXX).wav
    python3 scripts/make-rotation-fixture.py "$CLEAN_WAV" "$WAV2" "$WAV" 1.9 >/dev/null
    rm -f "$CLEAN_WAV" "$WAV2" "$AIFF2"
elif [ "$MODE" = "noise" ]; then
    # Continuous noise bed under and after speech (fan/AC scenario). The escape
    # path should submit within a couple of seconds of speech end instead of
    # waiting out the noise tail.
    NOISE_SECONDS=8
    CLEAN_WAV="$WAV"
    WAV=$(mktemp /tmp/bd-voice-noise.XXXXXX).wav
    python3 scripts/make-noise-fixture.py "$CLEAN_WAV" "$WAV" 4.5 "$NOISE_SECONDS" >/dev/null
    rm -f "$CLEAN_WAV"
fi

pkill -f "BlinkDive.app/Contents/MacOS" 2>/dev/null || true
# The endpoint timeline the clean/noise modes measure is the confirmation-on
# path; rotation mode exercises the confirm-off leading path and sets its own.
if [ "$MODE" != "rotation" ]; then
    defaults write org.blinkdive.app RunDirectCommands -bool false
fi
BLINKDIVE_AUDIO_INJECT="$WAV" BLINKDIVE_AUTOVOICE=1 \
    dist/BlinkDive.app/Contents/MacOS/BlinkDive --timings > "$LOG" 2>&1 &
APP_PID=$!
# The panel becomes frontmost when it appears; the session captures the window
# that was frontmost before that. Give the target a real frontmost window.
sleep 1.2
osascript -e 'tell application "TextEdit" to activate' 2>/dev/null || true
# Physical execution probe: the osascript scroll-bar value is unreliable on
# overlay scrollbars (it read 0.0 while the document visibly scrolled, which
# masked a real execution failure for days). AXVisibleCharacterRange moves
# with the actual view and is the dependable measurement.
read_vis() {
    osascript <<'OSEOF' 2>/dev/null
tell application "System Events"
    tell process "TextEdit"
        try
            set ta to text area 1 of scroll area 1 of window 1
            set r to value of attribute "AXVisibleCharacterRange" of ta
            return (item 1 of r) as text
        end try
    end tell
end tell
OSEOF
}
osascript -e 'tell application "System Events" to key code 126 using command down' 2>/dev/null || true
sleep 0.4
VIS_BEFORE=$(read_vis)
# Scroll down then scroll up nets zero displacement, so a before/after probe
# misses successful execution. Sample the visible range through the run and
# pass every sample to the assertion: any deviation proves physical scrolling.
VIS_SAMPLES=$(mktemp /tmp/bd-voice-vis.XXXXXX).log
(while true; do read_vis >> "$VIS_SAMPLES"; sleep 0.4; done) &
VIS_SAMPLER=$!
# Wait long enough for the whole injection plus the endpoint tail: autovoice
# fires 2s after launch, then the wav plays, then up to ~2s of endpointing.
WAV_SECONDS=$(python3 -c "
import struct, sys
data = open('$WAV', 'rb').read()
idx = data.find(b'data')
print(struct.unpack('<I', data[idx+4:idx+8])[0] / 2 / 16000)")
python3 -c "import time; time.sleep(min(max($WAV_SECONDS + 4, 8), 16))"
pkill -f "BlinkDive.app/Contents/MacOS" 2>/dev/null || true

kill $VIS_SAMPLER 2>/dev/null || true

python3 - "$LOG" "$NOISE_SECONDS" "$WAV_SECONDS" "$MODE" "$VIS_BEFORE" "$VIS_SAMPLES" <<'PYEOF'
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

rotation_mode = len(sys.argv) > 4 and sys.argv[4] == "rotation"
if rotation_mode:
    # Either path is a correct execution: the leading fire ideally wins, but
    # the endpoint safety net submits the same command when timing or noise
    # keeps leading back. Counting only leading fires mismeasures success.
    subs = [t for name, t in rows if name in ("voice_submit", "manual_submit")]
    leading = len([t for name, t in rows if name == "leading_fire"])
    print(f"submissions: {len(subs)} (need 2, {leading} via leading)")
    vis_before = sys.argv[5]
    try:
        samples = [line.strip() for line in open(sys.argv[6], errors="replace") if line.strip()]
    except OSError:
        samples = []
    deviated = [v for v in samples if vis_before and v != vis_before]
    moved = bool(deviated)
    print("physical scroll: " + ("view deviated to " + deviated[0] + " from " + vis_before if moved else "UNCHANGED"))
    ok = len(subs) >= 2 and moved
    print("ROTATION OK" if ok else "ROTATION FAILED")
    sys.exit(0 if ok else 1)
missing = [k for k in ("audio_injected",) if k not in events]
acted = "endpoint_quiet" in events or "stream_clause" in events or "voice_submit" in events
if missing or not acted:
    need = missing + ([] if acted else ["endpoint_quiet|stream_clause|voice_submit"])
    print(f"PIPELINE INCOMPLETE — missing: {', '.join(need)}")
    print("raw rows:", rows[:12])
    sys.exit(1)

noise_seconds = float(sys.argv[2]) if len(sys.argv) > 2 else 0.0
wav_seconds = float(sys.argv[3]) if len(sys.argv) > 3 else 0.0
start = events["audio_injected"]
# inject_end is not reliable: once the session submits, capture stops and the
# injection pump stops with it. The wav length is known exactly, so use it.
end = start + wav_seconds - noise_seconds  # real speech end, not the noise tail
endpoint = events.get("endpoint_quiet") or events.get("stream_clause") or events.get("voice_submit")
first = events.get("recog_first")
final = events.get("recog_final")

print(f"speech length:            {end - start:.2f}s")
if first:
    print(f"first partial:            {(first - start) * 1000:.0f}ms after injection start")
print(f"action after speech:      {(endpoint - end) * 1000:.0f}ms")
if final and "endpoint_quiet" in events:
    print(f"final flush after submit: {(final - events['endpoint_quiet']) * 1000:.0f}ms")
if noise_seconds:
    budget = noise_seconds - 1.0
    verdict = "ESCAPE OK" if (endpoint - end) < budget else "ESCAPE FAILED"
    print(f"noise tail:               {noise_seconds:.0f}s — endpoint {(endpoint - end):.2f}s after speech end: {verdict}")
print()
if not noise_seconds:
    print("reference: freefall v0.3.0 scroll action p50 is 875ms after speech end")
    print(f"this pipeline acted       {(endpoint - end) * 1000:.0f}ms after speech end")
PYEOF
rm -f "$AIFF" "$WAV" "$LOG"
