# Verify BlinkDive

GitHub Actions runs these Mac checks on every pull request and on `main`: `swift test`, `./scripts/build.sh`, and `swift run -c release DiveReplay`.

Run these commands from the project root.

```sh
swift test
swift run -c release DiveReplay
```

The portable replay checks late-result cancellation and times label lookup on a cached list.

To test the app, open a disposable window with two buttons labelled Save and Print and a separate counter for each button. Start both counters at zero.

These cases exercise the preview and cancellation paths. Separately check that an unambiguous local click runs directly and sensitive labels still wait for review.

1. Enter **Find Save** and verify the highlight.
2. Enter **Click Save**, then press **Stop**. Verify both counters remain at zero.
3. Enter **Click Save, actually click Print**. Check the preview, then press **Confirm**. Verify Print increments once and Save stays at zero.
4. Preview another click, move the window, and verify the proposal clears.

For desktop latency, measure from the first frame containing the target to the first correct highlight. Record recognition time and user confirmation time separately. For corrections, count any old action emitted after the new instruction as a failure.

## Verified sequence and correction

Open `Benchmarks/Appearance.html` and confirm `Open Settings then choose Dark then verify Dark mode enabled`. Expect a dark background and exactly two clicks in the page log, Settings then Dark.

Reload the page with `#slow` appended. Confirm `Open Settings then choose Light then verify Light mode enabled`. When the page shows Loading, edit the remaining steps to `Click Dark then verify Dark mode enabled`. Wait for the buttons to appear before submitting and confirming. Expect the same two clicks and background as before. Any Light click, missed click or repeated Settings click fails the test.

## Moving target test

Open `Benchmarks/Reaction.html` in a normal browser window. With Accessibility enabled, enter `Follow Target for 60 seconds` and confirm once. The compact bar shows the click count. Press Escape to stop. The first click starts the clock. Each subsequent click places the button at a different random grid position on the next animation frame. Keep the page visible at the same size. Save the results when it ends.

The page measures from the animation frame callback that sets the button position to the trusted click event. It records hits, off-target clicks within the page, and latency samples. A position must be disjoint from the last clicked position and stable across two reads. Follow accepts 1–60 seconds. Named controls use Accessibility. This test excludes speech, planning, confirmation and display scanout.

For the visual test, open the same page with `#visual` appended to the URL and enter `Follow blue square for 60 seconds`. The 16 × 16 canvas exposes no target labels. BlinkDive uses Screen Recording to locate a single solid square in the selected window. Blue, red and green squares are supported. Use a normal browser window, keep the full grid visible, and save the JSON after each run.

## Timing reference

To diagnose latency, quit BlinkDive and launch `dist/BlinkDive.app/Contents/MacOS/BlinkDive --timings > timings.csv`. Quit after the run to flush the trace. Timing rows contain BlinkDive, the stage name and elapsed milliseconds. Preview time starts at submission. Confirmation wait measures the time from preview to approval. Revalidation covers the checks after approval. Click dispatch includes validation and posting the mouse events. Use the page results to measure receipt. A single hit can involve several captures and detections.

To correlate clicks with application switches, `BlinkDive,event,name,uptime` records system uptime in seconds immediately after posting `mouse_down` and `mouse_up`, and when BlinkDive receives a `foreground_lost` notification during a task. A pending release still runs after cancellation.

For a typed target or sequence, `early_highlight` measures time from submission to requesting the first highlight from Accessibility. The pointer can appear while OCR is running. The app checks the merged result before offering confirmation. An ambiguous result clears the pointer. During dictation, a sequence can highlight its first target while the remaining steps are spoken.

For a successful sequence with final verification, `workflow_verified` measures time from confirmation through the last stable reading of the expected result. It includes revalidation and click dispatch.

The `speech_preview` timing starts when the app receives a revised transcript and ends when a local click proposal is ready. It excludes audio recognition and display refresh. Accessibility can supply the first preview while OCR is running. A correction or ambiguous match revokes the preview. Confirm reads the window again before dispatch.

`answer_ready` measures the question request through validation of the full answer. `speech_output_start` measures the delay from queuing the utterance to the speech synthesizer's start callback. Actual speaker latency depends on the audio device.

With screen recording enabled, `accessibility` measures time to the Accessibility result and `labels` measures time to the merged result. BlinkDive captures a fresh image and reads Accessibility again on each check. Matching window identity, geometry, image format and pixel digest allow reuse of the last OCR result or a request still in progress. The `ocr_reuse` row measures the lookup, including hashing. Editing a preview immediately revokes approval and keeps its in-memory OCR entry for up to five seconds to speed up the correction. Stop, hiding the bar and command completion clear it.

When macOS supplies network metrics, `planner_http` records whether the last connection was new or reused, milliseconds from request start to the first HTTP response byte, and total request milliseconds. A missing first byte is `unknown`. The first byte can be a response header. Use `planning` for the time through decoding and validation of the model reply.

Each planner request also emits `BlinkDive,planner_usage,prompt_tokens,completion_tokens,cached_prompt_tokens`, including failed requests. Counts come from the server's response. A missing count is `unknown`. Cached tokens are part of the prompt total. The trace omits commands, window labels and model replies.

Visual tracking uses a ScreenCaptureKit stream for the selected window during the confirmed run. Only the latest detection is retained. A fresh window capture must confirm a new position before a repeat click. To compare against polling alone on the same build, add `--snapshots` to the launch arguments.

## Live interruption replay & Windows test suites

This replay does not open a microphone or call a model. It compares the previous policy, which closes dictation before a run, with the live policy, which keeps one audio session and holds the next action when speech starts. A counter moves only when a press is released.

```sh
swift test --filter LiveReplayTests
swift run -c release DiveReplay
dotnet test Windows/LiveReplay.Tests -c Release
```

### Windows full verification & visual audit

Run the Windows suites (covering grammar, Chinese commands, pure-English grounding prompts, anti-loop guards, DPAPI secret storage, InstaBox hardware evaluation, and MCP tools):

```powershell
dotnet test Windows/LiveReplay.Tests -c Release
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
```

Build the self-contained single-file release and run the automated 8-check `--smoke-test` (all 5 Settings tabs, Dark ↔ Light theme switching, WPF native modules, DPAPI round-trip, ChatGPT OAuth & Whisper runtime, MCP window enumeration & frame diff) plus a clean-environment normal launch verification:

```powershell
./scripts/publish-windows.ps1
```

Capture rendered PNG screenshots across all Settings tabs (Dark, Light, search focus, InstaBox drawer, provider detail, and System Status) to inspect layout and contrast regressions visually:

```powershell
dist\windows-0.2.1\release\BlinkDive\BlinkDive.exe --settings-audit ./audit-out
```

## InstaBox desktop checks

Follow the [setup guide](INSTABOX_REMOTE_SETUP.md) on each desktop. Connect to an existing Laya + ASR server. Check that Laya is active, the ASR row has no desktop selection action, and cached weights remain inactive. Try a specific visible label and an ambiguous request. Verify that the latter asks for clarification when confidence is low. Check that Laya sends no screenshot or chat request.

Test GPU speech with a short sample. Disconnect and check that the speech switch resets. On macOS verify that the device prompt appears while the CLI waits, then disappears after sign-in. Do not record real device codes.
