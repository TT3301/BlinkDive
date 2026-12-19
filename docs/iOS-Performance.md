# iPhone control performance

Measured on the iPhone 17 Pro simulator (iOS 26.5) with the reviewed Settings
automation flow. Simulator numbers are not physical-device numbers; they exist
to compare implementations on one machine, not to claim absolute latencies.

## What dominates cost

XCTest's public input APIs wait for application quiescence before and after
every dispatch, and every element property (`isHittable`, `hasFocus`, `exists`)
is a separate automation round trip. During keyboard or navigation animation
each round trip can stall for seconds. BlinkDive therefore synthesizes the same
events directly after performing its own evidence checks, and reads state from
snapshots instead of repeated queries.

## Controlled comparison

Same screen, same gesture, same run (`testDirectInputLatencyBenchmark`):

| Dispatch | Mean per swipe |
| --- | --- |
| Public `swipeUp()`/`swipeDown()` | 1620 ms |
| BlinkDive direct synthesis | 500 ms |

The direct figure includes BlinkDive's own stability validation; both figures
include the measurement harness. Run-to-run variance is large; treat the ratio,
not the absolute values, as the evidence.

## Step timings in the reviewed flows

`Phone step timings` lines in the UI test log measure each approved step end to
end, including owner authorization and all validation:

| Step | Before | After optimization |
| --- | --- | --- |
| Type into Settings search | 8.9 s | 1.8–4.0 s |
| Tap a unique row | ~1.9 s | ~1.0 s |
| Launch Settings (warm) | 0.7 s | 0.34–0.7 s |

Typing cost is dominated by the mandatory safety work, not the text events
themselves (about 0.5 s at the proven 60 characters per second cadence):

1. Locate and hit-test the approved editable field.
2. Re-verify stability and tap without idle waits.
3. Re-locate the field after the keyboard re-renders it, proving focus from
   one snapshot — never hit-testing, since no tap follows.
4. Refuse secure fields, then synthesize text.

## Gesture physics boundaries

Verified by experiment (`testFastFlickOpensSpotlightAndPages`):

- Quick flick swipes scroll lists and paginate the Home Screen.
- Quick flicks do **not** open Spotlight, and neither do slow synthesized
  drags along the same path. Apple's public press-drag API does, so the
  Spotlight route keeps the slower press-and-drag gesture. Do not regress this.

## Fallbacks and safety

Direct synthesis is runtime-gated: if XCTest's event primitives are
unavailable or reject construction, every path falls back to the public API.
Evidence checks never fall back: accessibility/OCR evidence for coordinate
taps, focus proof before typing, secure-field refusal, alert detection, and
exactly-once owner authorization all run regardless of the dispatch mechanism.

## Honest gaps

- No physical iPhone measurements yet. Simulator automation timing differs
  from hardware, and the private event primitives must be validated on a
  physical device before claims extend there.
- No controlled BlinkDive-versus-Poki benchmark exists. Claims of superiority
  require same-device, same-task, randomized repeated measurement first.
