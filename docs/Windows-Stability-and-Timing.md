# BlinkDive Windows Stability & Stage Timing

## Fixes included in this build

| Situation | Behavior in this build |
| --- | --- |
| An app's Windows UI Automation hangs and the user retries | Waits are bounded; only one real read task is allowed per process, so a previous timeout never spawns a pile of background reads. At most two globally, held until the native call actually returns. Stale results from a canceled read are never delivered to the current command. |
| Gemini dictation sends too slowly | If the audio queue overflows, the interrupted sentence is dropped and the user is asked to repeat it, instead of treating a transcript with missing words as a complete command; final callbacks queued before the failure cannot refill the confirmation box. This path is still Gemini dictation, not full-duplex voice. |
| No target was pinned when speaking started, or the window changed before recognition finished | Click, type, scroll, and Find require the original window to still exist; Ask and Stop perform no desktop action and don't require it. |
| The first half was a Find, but the recognizer changed the final version to a Click | This dictation stays read-only; only an explicit new Find target or Stop can update it. A click command is accepted only in the next turn. |
| Pressing Esc during a multi-step run, then accidentally pressing Return | The confirmed command sequence is cleared when execution starts, so it isn't left in the input box to rerun. Clicks already sent cannot be undone. |
| Mixed 100% / 150% scaling with a secondary display on the left or top | Dock position uses Windows physical pixel coordinates; only control sizes and margins are scaled. Layout is redone after a DPI change; native display behavior still needs verification on dual monitors. |
| Want to know whether the slowdown is in dictation, confirmation, UIA, OCR, or input delivery | Optional local stage timing. Off by default; it never collects text, windows, paths, audio, or screenshots, and never sends anything over the network. |
| Visual grounding, multi-step hangs, and theme switching | `GroundingSkill` now uses English-only prompts, adds `[SELECTED]` selection-state detection, repeat-click / scroll-edge / no-change circuit breakers, and per-monitor DPI coordinate correction. Settings removed the experimental `ThemeMode` that caused light → dark freezes, switching instantly with frozen brushes instead, covered by `--smoke-test` and `--settings-audit`. |
| Voice queuing, remote ASR HTTP 500, and cancel/resubmit races | `AsrCoordinator` limits work to 1 active + 1 latest pending segment, circuit-breaks repeatedly failing remote ASR endpoints for 30s, cancels in-flight HTTP/Whisper work immediately, and hands off safely if a new segment arrives while cancellation unwinds. `RemoteAsr` auto-retries unsupported ISO language codes and caches endpoints; `LocalWhisperAsr` uses unified locking, non-blocking partial checks, fast local fallback tiers, and a bounded `Shutdown()` wait. |
| Misrouting websites/videos as apps, lost context, and Laya loops | `TargetClassifier` resolves websites before apps, strips browser/app suffixes cleanly, groups main-feed `SearchResultCard` entries to exclude left-rail nav and `Sponsored` ads, and applies Damerau-Levenshtein fuzzy matching for ASR typos. `SessionContext` retains recent app/site/search/topic context for pronoun and ordinal video requests, filters vocal noise, bypasses stale `PendingQuestion` state on standalone commands, and prevents `LayaModel` from offering `launch:` for the already-frontmost window. |

`scripts/publish-windows.ps1` produces the self-contained single-file release and runs `--smoke-test` on the extracted package. Quit any existing tray instance first for the separate clean launch check.

## How to try it on Windows first

Quit any running BlinkDive tray app, then extract `BlinkDive-0.2.2-Windows-x64.zip` (or run the local build `dist\windows-0.2.2\release\BlinkDive\BlinkDive.exe`). It is self-contained x64 and does not require installing the .NET runtime. The program is unsigned; don't change security policies on school or work computers — if policy blocks it, use your own isolated test machine or build from source.

Open `WindowsParity.html` in a browser, keep it in front, then summon BlinkDive. Type first — no model, no API key:

```text
Local task Click Settings then click Dark then verify Dark mode enabled
```

- **Standard**: 0 clicks before confirming, 2 after; "Dark mode enabled" appears.
- **Slow**: Press Esc after Settings; when Dark appears, it's still 1 click, and pressing Return doesn't rerun.
- **Duplicate / Premature result**: Only Settings gets clicked; if names are duplicated, or a result that should only appear at the end shows up early, it must stop rather than guess.
- **Hover changes target**: A button that only changes when hovered must not be clicked. Start with the mouse elsewhere on the page.
- Also test mixed DPI (for example 100% / 150% side by side) and spoken corrections, using built-in local dictation or typing — no model needed. A missing microphone or English system speech pack is not a model-quality failure.

## How to enable stage logs

Fully quit the tray app. In PowerShell, from that Windows folder, run:

```powershell
$env:BLINKDIVE_LOCAL_TIMINGS = "1"
Start-Process -FilePath ".\candidate\BlinkDive.exe"
```

Use only fake data on the test page. The log is at `%LOCALAPPDATA%\BlinkDive\Diagnostics\timings.tsv`.
Each launch with timing explicitly enabled overwrites the previous log; save a copy first if you want to compare.
After quitting, run `Remove-Item Env:BLINKDIVE_LOCAL_TIMINGS`; normal launches don't record anything.
The log contains only a random round ID, fixed stage names, and microseconds relative to the start of that round, and stops recording once it reaches its limit.

Open the TSV directly in Notepad, or on a computer with Python 3:

```powershell
python .\windows-timing-summary.py "$env:LOCALAPPDATA\BlinkDive\Diagnostics\timings.tsv"
```

- `PreviewReady` means the result has been parsed; it doesn't guarantee pixels are on screen at that moment.
- `Confirmed` is recorded when the user actually confirms. Don't add `PreviewReady → Confirmed` to pure machine speed.
- `InputSent` means input was handed to the system, not that the target app has processed it. Use `ResultVerified` or the test page receipt to judge success.
- Voice has startup, first recognition, and final transcript stages. Timing does not start from the real voice endpoint, and an explicit voice-review session may be split across two IDs.
- Without reliable real-device sequences, don't report end-to-end p95 — and never convert Freefall's offline simulation table into a win or loss.

Use the same test page, same machine, and same confirmation policy, at least 20 pairs per scenario with cold and warm runs separated, before comparing with Freefall. If the log file isn't created on disk, normal operation is not blocked. You don't need to send or upload the table; share verification results only if you want to.
