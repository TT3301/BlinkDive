# Voice recognition latency

Measured on an Apple Silicon Mac with the streaming recognizers driven from
16 kHz mono WAV rendered by `say`, fed in real-time chunks exactly as the
capture tap delivers them. Synthetic voices are crisper than natural speech;
absolute numbers shift with real microphones, but the ordering of the two
engines is a property of their architectures, not of the audio.

## Transcript availability for "scroll down three times" (1.76 s of speech)

| Milestone | Earlybird-29M (predictive) | Parakeet EOU 160 ms (chunked) |
| --- | ---: | ---: |
| First correct word visible | 423 ms into speech | ~1.3 s into speech |
| Full correct transcript present | **1.51 s — before speech ends** | 2.72 s (~950 ms after speech end) |
| End-of-utterance final | flush on demand, ~5 ms | ~2.3 s of trailing silence required |

Earlybird emits each word as it ends (its training target is word prediction
roughly 90 ms ahead of the acoustics), so a settled command is available to
the speculative execution pipeline essentially when the speaker finishes.
The chunked stream emits partials roughly 700–900 ms behind the acoustics
and its end-of-utterance head needs on the order of two seconds of trailing
silence regardless of the debounce setting, so finalization always comes
from silence endpointing rather than the model.

## Accuracy probes (batch transcription, synthetic voice)

| Utterance | Result | Word confidences |
| --- | --- | --- |
| scroll down three times | exact | 0.75–1.00 |
| click settings | exact | 0.95+ |
| click save then type meeting notes in the search field and press return (4.2 s) | exact | 0.48–1.00, key verbs/nouns ≥ 0.86 |

Low-confidence mishearings during the first syllables self-correct within
100–200 ms (`Squirtle` 0.04 → `Scrull` 0.07 → `Scroll` 0.77), which is why
the hands-free early path stands down whenever any word in the latest
update is uncertain.

## Engine cost

- Inference runs at roughly 80x real time (22 ms for 1.76 s of audio) on the
  vendored Accelerate implementation, streaming in 80 ms steps.
- Model weights are 17 MB bundled, loaded in ~55 ms, kept packed in memory.
- One CPU core of streaming load is on the order of one percent.

## Known artifacts

- Trailing punctuation flickers as silence settles (`times` ↔ `times.`).
  The dictation layer folds casing and trailing punctuation before
  forwarding; without that, endpointing starves.
- Synthetic-voice confidences run lower than natural speech. The 0.96
  review threshold is inherited from upstream tuning and needs real-world
  validation.

## Confidence calibration for the review gate

Synthetic speech across voices (Samantha, Fred, Daniel correct; Albert, Wobble,
Bells deliberately hard), measured with `bench/voice` word confidences:

| outcome | min word confidence |
| --- | --- |
| correct finals | 0.23-0.87, most 0.48+ |
| incorrect finals ("Scroomed on free time", "Scrolled up three times", "Screw down") | 0.08-0.34 |

The inherited 0.96 threshold routed virtually every command to manual review,
nullifying the predictive pipeline. 0.5 accepts clean recognition while every
observed mishearing still routes to review. Correct transcripts occasionally
show onset-word dips to 0.23-0.24, so some good commands will still be
reviewed; real-speech validation should refine or replace this signal
(first-word exclusion and stability-aware gating are candidates).


## Command-vocabulary calibration sweep (December 2026)

`say`-synthesized commands through the bench harness; all transcribe exactly
and every minimum word confidence clears the 0.5 review threshold:

| command | min conf | correct transcript lead vs speech end |
| --- | ---: | ---: |
| click save | 0.79 | 288 ms |
| open safari | 0.66 | 235 ms |
| press return | 0.91 | 278 ms |
| type hello in the search field | 0.53 | 246 ms |
| go back | 0.99 | 350 ms |
| page down | 0.56 | 306 ms |

Inference runs 5.9-10x realtime on this machine across the sweep.


## Cross-voice robustness (December 2026)

Same command across synthesizer voices:

| voice | min conf | correct transcript lead |
| --- | ---: | ---: |
| Samantha | 0.87 | 473 ms |
| Alex | 0.87 | 473 ms |
| Karen | 0.73 | 521 ms |
| Fred (robotic) | 0.48 | only in final flush |

Natural-quality voices clear the 0.5 review gate comfortably. Fred's robotic
timbre is the hard case: the text is correct but confidence dips just below
the gate, so the command would be held for review — the designed tradeoff,
since the review path exists precisely for uncertain recognition.
