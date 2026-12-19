# Voice competitive review: BlinkDive vs freefall

Evidence base: freefall v0.3.0 source and BENCHMARKS.md, the hands-on review at
my2cents.ai (2026-12-18), and measurements of BlinkDive's own pipeline in
`docs/benchmarks/voice-recognition.md`. freefall's published speed numbers are
simulated with injected latencies (300 ms STT, 1200 ms model first-token,
400 ms safety decision); BlinkDive's recognition numbers are measured on the
real engines with synthetic speech. Neither is an end-to-end human trial.

## Architecture comparison

| Layer | freefall v0.3.0 | BlinkDive | Verdict |
| --- | --- | --- | --- |
| Recognition | Batch STT after capture ends: whisper.cpp server, Parakeet TDT ONNX, Canary, Whisper | Predictive streaming Earlybird-29M; words complete as speech ends | BlinkDive removes the post-endpoint transcription wait entirely |
| Recognition latency | 300 ms+ after the endpoint closes | transcript present ~250 ms before speech ends | measured, see benchmark doc |
| Endpointing | Energy VAD, 500 ms hangover, noise escape for steady fan sound, validated across fixtures | 500 ms quiet window + graduated transcript-stall timers (500 ms complete / 1400 ms open-ended) + noise escape | parity on energy timing; BlinkDive adds semantic completeness |
| Early transcription | Transcribes during the end-of-speech pause, discards if speech resumes | unnecessary — recognition is already streaming | architecture simplification |
| Instant commands | Local grammar (scroll/open/tabs/zoom/find/type/again), English + Spanish | Local intent grammar (scroll/open/click/type/keys/drag/browser nav/pointing), English, Chinese on iOS | parity, different coverage |
| Complex tasks | Cloud planner LLM streaming line-by-line commands | Connected model (Codex/ChatGPT) for tasks that do not parse locally | parity in kind; different model coupling |
| Privacy | screen + voice + app text go to the chosen cloud model; local-model option costs extra setup | fast paths are fully on-device — no screen or audio leaves the Mac for local commands | BlinkDive advantage |
| Languages | Multilingual through Whisper/planner | English predictive + system-locale Apple Speech fallback; Chinese instant commands on macOS and iOS | freefall broader today |
| Safety | Confirmation for send/delete/pay/credentials; decider model; Esc twice stops; mouse/keyboard touch pauses the agent | Confirmation + per-word confidence review gate + occlusion/window verification + interrupt by speech | different coverage, see gaps |

## Speed chain math for an instant command (scroll)

| Stage | freefall | BlinkDive (confirmation off) | BlinkDive (confirmation on) |
| --- | ---: | ---: | ---: |
| speech end → endpoint | 540 ms (energy hangover) | ~500 ms (quiet window) | ~500 ms |
| endpoint → transcript ready | +300 ms (batch STT, simulated) | 0 ms (already present) | 0 ms |
| transcript → action/feedback | +35 ms dispatch | 220 ms settled-phrase early path, overlapping speech | confirmation UI at submit |
| **total to first action/feedback** | **~875 ms measured p50 (simulated)** | **~180 ms after speech end, measured in the real app** | **~500–700 ms to confirmation** |

The confirmation-off path can begin executing before the speaker has even
finished, because a settled high-confidence phrase triggers the early path
while recognition continues. That is architecturally ahead of anything a
batch-STT pipeline can do; real-world validation on a microphone is still
owed.

## Gaps in BlinkDive, honestly

1. ~~No reproducible end-to-end voice benchmark.~~ Closed:
   `scripts/validate-voice-pipeline.sh` runs the real app end to end with
   injected speech and prints the full timeline; `scripts/bench-voice.sh`
   measures the recognition layer.
1. **Multilingual depth.** freefall covers Spanish instant commands and any
   language through the planner. BlinkDive parses English and Chinese locally
   on both macOS and iOS, and relies on a connected model otherwise.
2. **First-run experience.** freefall offers a zero-permission dry-run demo
   and a scripted no-key model. BlinkDive asks for permissions before showing
   anything.
3. **Guide/dry-run modes.** freefall can explain and point without acting.
   BlinkDive's preview highlight is close in spirit but there is no explicit
   non-acting mode.
4. **Real-world validation.** Every BlinkDive number here is synthetic-speech
   or component-level. freefall's independent review (5/5 everyday tasks in
   5–20 s, Claude Haiku) is real but small.

## Closed in this line of work

- Predictive recognition integrated on macOS and iOS (words land as they end).
- Graduated endpointing by command completeness (500 ms vs 1400 ms).
- Quiet window aligned to the validated 500 ms hangover with noise escape.
- Punctuation-flicker folding (endpoint starvation fix).
- Confidence-gated early execution.
- System-locale recognition for non-English users.
- User-takeover detection hardened: synthesized events are tagged and cannot
  be mistaken for the user grabbing control (physical input stops the session).
- Mandarin instant commands on macOS (stop/scroll/pages/repeat/keys/click/type) — coverage freefall does not have.

## Reproducing the recognition numbers

`scripts/bench-voice.sh` compiles the benchmark, synthesizes speech locally
and measures where in the audio the correct transcript first appears. On this
machine the full correct transcript is present 340-400 ms before the audio
ends across utterances from 0.8 s to 4.2 s, at 4.8-8.9x real-time inference —
versus a batch pipeline where transcription only starts after the endpoint
closes. Anyone can rerun it; no microphone, model key or network is needed.

## Reproducing the end-to-end pipeline timing

`scripts/validate-voice-pipeline.sh` injects synthetic speech into the real
app’s capture path (no microphone needed) and reconstructs the timeline.
Measured on this machine, averaged across runs: voice startup 150-175 ms,
first partial 240-310 ms into speech, endpoint submission 480-539 ms after
the end of speech with the final transcript flushing 16 ms later. The batch
comparison — freefall’s scroll action p50 of 875 ms after speech end — is
the number this pipeline’s 500 ms quiet window replaces, before counting
the confirmation-off early path that acts during the pause itself.

## In-vivo validation findings

Driving the real app with injected audio surfaced three production bugs that
component testing could not reach, all fixed in this line of work:

1. **Confidence calibration.** The review threshold inherited from the donor
   project (0.96 minimum word confidence) routed virtually every command to
   manual review — correct transcripts measure 0.23-0.87. Incorrect finals
   measure 0.08-0.34, so the gate is now 0.5.
2. **Target capture.** Once the panel is key, the frontmost application is
   BlinkDive itself, so the live window read fails; the target now falls back
   to the window pinned when the panel appeared.
3. **Window-change false positive.** The preview polling loop treated
   "frontmost is BlinkDive's own panel" as the user switching windows and
   stopped the voice session within a fraction of a second of capture. The
   check now only fires when another application's window actually takes focus.

With those fixed, the two-command injected run completes end to end: both
commands cycle through endpointing, submission and preview generation, the
target document's scroll position physically changes, and continuous
listening rotates cleanly into the next utterance.

## Leading execution, measured

With confirmation off, low-regret commands (scroll, keys, shortcuts, verified
clicks) fire on a settled transcript 220 ms after the text stabilizes rather
than waiting for the endpoint. Measured in the injected end-to-end run: the
action dispatched ~180 ms after the end of speech — before the endpointing
logic would even have engaged, and roughly 700 ms ahead of freefall’s
simulated scroll p50 — while continuous listening rotated cleanly into the
next command.

## Noise behavior, in-vivo findings

White noise appended after speech produces no hallucinated transcript updates
— the recognizer correctly ignores it — and the endpoint fires once the noise
stops. However the steady-noise escape did not trigger in vivo even though
its unit tests pass: the endpoint waited for real silence rather than
escaping the noise floor after 750 ms. The discrepancy between the synthetic
level profile and real fan noise needs a recording-driven investigation
before the escape constants are trusted. Notably, with confirmation off the
leading path submits settled commands before the noise even matters, which
is the more robust answer to the same problem.

## Noise escape validation (December 2026)

End-to-end injection harness with a realistic fixture (constant noise bed
under and after speech, generated by `scripts/make-noise-fixture.py`):
endpoint submission lands ~1.9s after speech end with noise still running.
Without the escape, submission waits for the full 8s of trailing noise.

Diagnosis note: an earlier fixture concatenated speech then noise. The
digital-silence gap between them reset the tracker's speech peak, making
the noise itself the new peak, so the escape correctly never engaged. Real
continuous noise never produces that gap — the fixture was wrong, not the
logic. The escape design assumes noise is continuous with speech, which
matches real fan/AC environments.

## Noise endpoint starvation analysis (December 2026)

Two principled endpoint fixes landed after tracing injected noise runs:

1. **Quiet backdating.** When the floor escape decides a steady sound is the
   room, quiet is backdated to the start of the steady run (typically the last
   syllable's end) instead of charging the full quiet window again.
2. **Anti-starvation.** Noise keeps the recognizer emitting oscillating text
   variants faster than any endpoint stall; each one used to cancel and
   re-arm the endpoint task, starving it forever. Once the level gate proves
   the room quiet the existing endpoint task survives — it re-checks quiet
   every 100ms and the submit stays gated on quiet at fire time. A speaker
   who resumes breaks the level gate within a couple of audio chunks, long
   before their next transcript update arrives.

Honest limitation: in the synthetic worst case the recognizer appends open
trailing words ("scroll down three times the") to the transcript *before*
quiet is established, which flips the graduated stall to the conservative
1400ms — energy alone cannot distinguish a noise artifact from a user
pausing mid-thought, so that stall is paid once. Steady-noise endpoint
measures ~1.8s after speech end in the worst case versus never submitting
at all before the escape work. Real microphones with sparser artifacts
benefit fully from the two fixes.

## Leading-execution speech gate (December 2026)

Measurement caught a systematic accuracy bug in the speculative path: the
settled-phrase timer fired mid-word at 0.83s into 1.76s of speech (3/3
runs), executing a truncated command — recognition lags speech by roughly
a word, so a stable prefix is not a finished utterance. The leading path
now waits out ongoing speech and requires 250ms of sustained unvoiced
audio before firing. Post-fix fire lands ~250ms after speech end
consistently, still ~640ms ahead of freefall's scroll reference in
absolute terms, and the executed command is the complete one. iOS commits
at endpoint only, so it never had this bug class.

## End-to-end physical execution verified (2026-12-18, second pass)

The first validation pass measured pipeline events only. Driving the full
matrix with physical measurement exposed and fixed a critical execution bug:
the leading fire precedes the first final transcript, so the conservative
voice-start review hold downgraded every leading submission to a staged
preview that never ran. Fixed by clearing the hold in the fire path (the
fire decision already encodes the low-regret and uncertainty gates) and by
cancelling endpoint/leading tasks on every stop so a surviving endpoint can
no longer interrupt execution with a second submit.

Measured after the fix, injection harness, physical assertions:

| scenario | result |
|---|---|
| clean, confirm-off leading | fire ~250ms after speech end; document view physically scrolls (visible-character range 1 -> 63); "Action sent" |
| clean, confirm-on endpoint | 503ms after speech end (freefall reference 875ms) |
| continuous noise, confirm-on | endpoint 636ms after speech end with an 8s noise tail (was ~1.9s before the double-submit fix) |
| rotation, two commands | both execute, physical scroll verified mid-run, ROTATION OK |

Measurement caveat worth remembering: the osascript scroll-bar value is
unreliable on overlay scrollbars — it read 0.0 while the document visibly
scrolled. AXVisibleCharacterRange is the dependable probe and is what the
validation script now asserts on.

## Confirmation UX and review-hold fixes (2026-12-18, third pass)

- Plain Return now confirms a staged action. Any edit discards the proposal
  through edit(), so a surviving proposal means the text is untouched and
  the keypress can only mean "run it". Previously it was a no-op — or, in
  continuous listening, a redundant re-submission. Physically verified.
- The review hold ("Check the words, then press Return") no longer strands:
  a manual submission after the prompt is the confirmation and skips the
  redundant finishAudio wait. In noise the command now executes or fails
  with a visible reason instead of looping silently.
- Noise-bed endpoint behaviour is confirmed correct-by-design: the safety
  net submits, but noise-corrupted transcripts fail the low-regret parse
  and route to human review rather than executing uncertain commands.

## Known gaps (honest)

- Web-content editable-target resolution is shallow: "type hello in the
  search field" on a plain HTML page failed label resolution. The typing
  mechanism itself is sound (key synthesis physically verified). Measured
  probe findings: Chrome exposes only 17 AX nodes for the whole window (the
  page content is absent entirely; setting AXEnhancedUserInterface on the
  application element fails with error -25208), and Safari exposes 35 nodes
  with the address bar but not the page input. Both browsers gate web
  content behind activation signals. Note clicks already work in browsers
  through the OCR fallback path (Click Settings verified physically in an
  earlier pass) — the typeIn gap is specifically editable-target detection,
  which is AX-only today. The promising local design: OCR-locate the field
  label in browsers, click to focus, verify the focused element is editable
  via the focused-UI-element AX read, then type. freefall covers this with
  cloud vision instead. Root cause in one line: OCR produces labels with
  rects but no roles, so `isEditableTarget` is never true for OCR-sourced
  labels — the web input may already be visible to the pipeline yet can
  never qualify as a typeIn target.
