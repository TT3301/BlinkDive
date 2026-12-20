<p align="center">
  <img src="docs/media/icon.png" width="96" alt="">
</p>

<h1 align="center">BlinkDive</h1>

<p align="center">
  <strong>Control your desktop with a sentence.</strong><br>
  Speak or type. Review the highlighted target and confirm.
</p>

<p align="center">
  <a href="#install">Install</a> &thinsp;
  <a href="#commands">Commands</a> &thinsp;
  <a href="iOS/README.md">iPhone</a> &thinsp;
  <a href="Windows/README.md">Windows</a> &thinsp;
  <a href="docs/benchmarks/">Benchmarks</a> &thinsp;
  <a href="docs/Models.md">Models</a> &thinsp;
  <a href="docs/InstaBox-Windows-Handoff.md">InstaBox handoff</a>
</p>

<p align="center">
&thinsp; <a href="https://linux.do/"><img src="docs/media/linux-do.svg" align="absmiddle" width="90" height="32" alt="LINUX DO community"></a>
</p>

> [!WARNING]
> **BlinkDive is beta software.** It moves your pointer, types and clicks on
> your own machines after an on-screen review. Read the preview before every
> confirmation, keep **Confirm before running** on while you evaluate it, and
> test with non-sensitive work only. macOS builds are ad hoc signed and not
> notarized by Apple.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/preview.png">
  <img src="docs/media/BlueSquare.webp" alt="BlinkDive tracking a blue square in the macOS reaction test">
</picture>

BlinkDive runs in the macOS menu bar, the Windows system tray or on iPhone. It reads the front window and recognizes missing labels on device. Direct commands work offline. Connect a model only if you want planning, questions and spoken replies.

## Install

**macOS 14+** — one command clones, builds, installs and launches:

```sh
curl -fsSL https://raw.githubusercontent.com/byte271/BlinkDive/main/install.sh | bash
```

**iPhone** — sign the IPA with your own certificate: [iOS guide](iOS/README.md)

**Windows 10 (2004+) / 11 x64** — preview build and pairing: [Windows guide](Windows/README.md)

## First run

1. Choose **Show BlinkDive** from the menu bar bird icon. The bar opens before any permission prompt.
2. Grant **Accessibility** and **Screen Recording** when you are ready to control another app, then reopen BlinkDive.
3. Type `Find Settings` and press <kbd>Return</kbd>. The pointer marks the match.
4. Try `Click Settings`. Review the highlight and press **Confirm**.
5. Turn on **Guide mode** in **Settings…** to highlight and review without clicking, typing or scrolling.

| Shortcut | Action |
| --- | --- |
| <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>Space</kbd> | Show or hide the bar |
| <kbd>⌘</kbd> <kbd>D</kbd> | Start dictation |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Confirm a preview |
| <kbd>Esc</kbd> | Stop |

In **Settings…**, turning off **Confirm before running** runs direct commands on final input. Model plans still need confirmation. **Guide mode** keeps every confirmed action as a preview.

## Commands

| Try saying or typing | What happens |
| --- | --- |
| `Find Export` | Highlight a unique match. |
| `Click the Save button on the right` | Pick the rightmost Save button when unambiguous. |
| `Click Save, actually click Print` | Discard Save and preview Print. |
| `Focus the search field` | Select the field or leave the cursor there. |
| `Type Draft 1` | Insert one line into a focused, non-secure field. |
| `Type invoice in the search field` | Focus a validated field and type; add `then press Return` to submit after review. |
| `Scroll down` / `Page down` / `Again` | Viewport-aware scroll at the pointer; repeat within fifteen seconds. |
| `Press Return` / `Press Command Space` | One whitelisted key or shortcut; blocked in password fields. |
| `Back` / `Reload page` / `Open new tab` | Browser navigation when a known browser is active. |
| `Launch Safari` / `Open the Notes app` | Open a matching installed app. |
| `Open example.com` | Open a validated web address after review. |
| `Click` / `Double click` / `Right click` | Use the current pointer position after preview. |
| `Click point 500 250 for Blue square` | Coordinate-normalized visual click. |
| `Drag point 100 200 to 800 700 for File icon` | Guarded visual drag. |
| `Save routine X: Click A then click B` / `Run routine X` | Save and replay per-app recipes with revalidation. |
| `Turn on notifications` | Propose a click only if the checkbox is off. |
| `Follow Target for 10 seconds` | Click the control each time it settles elsewhere. |

Use the full visible label for OCR-only text. For repeated labels add `leftmost`, `rightmost`, `topmost` or `bottommost`.

### Sequences

> Click Settings then click Dark then verify Dark mode enabled

One confirmation runs the chain. Between clicks the next label must appear in the same window and hold its position across two readings. <kbd>Esc</kbd> stops. The [Appearance example](Benchmarks/Appearance.html) is a safe playground.

<details>
<summary><strong>Dictation and spoken corrections</strong></summary>

Press <kbd>⌘</kbd> <kbd>D</kbd> or use the microphone in the bar. Recognition is predictive and on-device: the bundled Earlybird-29M streaming engine emits each word as you finish it rather than a beat later, with per-word confidence deciding when a transcript must be eyeballed first. Audio never leaves this Mac. In **Settings → General → Live** choose **BlinkDive Live**: it can stop the next action while you speak, and an early settled phrase can start sooner with confirmation off. Delete, Send and model plans always wait for review.

Say `Click Save, actually… Print` — the first preview is discarded at the correction, and a correction during confirmation cancels the pending click. Words after `Type` are literal. `Stop` halts dictation; spoken replies can be interrupted by speech when echo-cancelling voice processing is available.

Measured end to end with injected speech (`scripts/validate-voice-pipeline.sh`, reproducible without a microphone): a low-regret command with confirmation off starts executing about a quarter second after you stop speaking, and the confirmation path submits in about half a second — against a published 875 ms reference for cloud-planner pipelines. Steady fan noise neither blocks submission nor triggers it early.

</details>

<details>
<summary><strong>Blue square demo and benchmarks</strong></summary>

```sh
open "file://$PWD/Benchmarks/Reaction.html#visual"
```

Say `Follow blue square for 20 seconds`, review and confirm. Each click moves the square; BlinkDive finds its new position and clicks again. The page downloads per-hit latency JSON for repeatable comparisons. [More benchmark pages →](docs/benchmarks/)

</details>

## Connect a model

Optional. **Settings… → Models** supports Chat Completions, OpenAI Responses, Anthropic Messages, Gemini, Ollama and a custom adapter. Questions send only what you type; desktop plans send window labels — screenshots never leave the device. [Configuration details →](docs/Models.md)

Codex CLI users can register BlinkDive as a local MCP server from **Settings → Connections → Add to Codex**; every `desktop_action` still requires local confirmation.

## Build from source

```sh
git clone https://github.com/byte271/BlinkDive.git
cd BlinkDive
./scripts/build.sh
open dist/BlinkDive.app
```

`swift test` runs the core suite; `swift run -c release DiveReplay` runs the portable replay. The [verification guide](docs/Verification.md) covers live window tests and timing traces.

## Acknowledgements

Compute sponsored by InstaBox (https://instabox.sh)

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for the original MIT terms covering code from earlier previews.
