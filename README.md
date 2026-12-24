<p align="center">
  <img src="docs/media/icon.png" width="96" alt="">
</p>

<h1 align="center">BlinkDive</h1>

<p align="center">
  <strong>Control your desktop with a sentence.</strong><br>
  Speak or type in English or Chinese. Find a control, open an app or run a command.
</p>

<p align="center">
  <a href="#install">Install</a> &thinsp;·&thinsp;
  <a href="#commands">Commands</a> &thinsp;·&thinsp;
  <a href="Windows/README.md">Windows</a> &thinsp;·&thinsp;
  <a href="iOS/README.md">iPhone</a> &thinsp;·&thinsp;
  <a href="docs/Models.md">Models</a> &thinsp;·&thinsp;
  <a href="docs/INSTABOX_REMOTE_SETUP.md">InstaBox GPU</a> &thinsp;·&thinsp;
  <a href="docs/benchmarks/">Benchmarks</a>
</p>

<p align="center">
  <a href="https://linux.do/"><img src="docs/media/linux-do.svg" align="absmiddle" width="90" height="32" alt="LINUX DO community"></a>
</p>

<p align="center">
  <sub>Compute sponsored by</sub><br>
  <a href="https://instabox.sh"><img src="docs/media/instabox.svg" align="absmiddle" width="96" height="32" alt="InstaBox — Compute Sponsor"></a>
</p>

> [!NOTE]
> BlinkDive can move your pointer, type and click. Clear, locally resolved commands run directly by default.
> Sensitive actions such as Send, Delete and Pay still require review. Press **Esc** to stop.
> macOS builds are locally signed and unnotarized. Windows binaries are unsigned.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/preview.png">
  <img src="docs/media/BlueSquare.webp" alt="BlinkDive real-world macOS voice demo: GitHub target preview, System Settings multi-step command, and hands-free app launch">
</picture>

<p align="center">
  <sub>Real-world macOS voice demo (GitHub, System Settings, Dark Mode Calculator launch) — <a href="docs/media/BlueSquare.mp4">Watch with voice audio (MP4)</a></sub>
</p>

BlinkDive runs in the **macOS menu bar**, the **Windows system tray**, and on **iPhone**. It reads the front window via Accessibility / Windows UI Automation and recognizes unlabeled text locally via on-device OCR. Direct commands work completely offline. Connect ChatGPT, an encrypted InstaBox GPU, or any of 300+ AI providers only when you want autonomous multi-step planning, visual grounding, questions, and spoken replies.

## Highlights

- **Cross-platform native apps**: Unified pure-black left-sidebar Settings, instant **App Language** switching (`English / 繁體中文 / 简体中文`), **6 Icon Color themes**, and **Christmas DIY Studio** (Snowfall, perched Snowman/Santa Hat/Tree, and custom freehand drawing sticker on the input bar) across macOS 14+ (SwiftUI), Windows 10/11 (native WPF .NET 10 single-file x64), and Dual-Mode Liquid Glass iPhone (iOS 17–27).
- **Fast local-first voice**: Predictive on-device Earlybird-29M streaming on macOS & iOS; **BlinkDive Live** (offline Whisper / local ASR), **Codex Live** (ChatGPT Voice over open-mic), and **Gemini Live** on Windows. Hands-free continuous listening supports stopping and steering. Incremental execution while still speaking is experimental; for predictable multi-step tasks, finish the command before starting.
- **Models** — Connect ChatGPT, an InstaBox GPU or a provider from [models.dev](https://models.dev). Both desktops can deploy models, switch loaded planners and use optional GPU speech recognition.
- **Desktop observation**: Explicit display targeting, more conservative website/app/control routing, speech correction with visible review, and a dedicated Qwen3-VL current-window image path.
- **Local experience**: Verified outcomes and repeated failures adjust future candidate rankings without retraining a model. Rules are scoped to the same app and goal; they never replay old coordinates. Back up and restore local experience with private, platform-specific `.bdive` files, or reset the app and run first-time setup again.
- **Visual Grounding & Anti-Loop Safety**: Pure-English grounding skill ([`skills/blinkdive-grounding/SKILL.md`](skills/blinkdive-grounding/SKILL.md)), Set-of-Mark visual annotations with per-monitor DPI alignment, selection-state detection (`[SELECTED]`), and programmatic repeat-click / scroll-edge / no-change circuit breakers.
- **MCP Server for Coding Agents**: Register BlinkDive with Codex CLI, Claude Desktop, Cursor, or VS Code (`--mcp`) with one-time user-authorized `session_manage` scoping and before/after frame-diff verification.

## Install

**[Download BlinkDive v0.2.4](https://github.com/byte271/BlinkDive/releases/tag/v0.2.4)** · [Release notes and checksums](docs/Release-0.2.4.md)

The [macOS ZIP](https://github.com/byte271/BlinkDive/releases/download/v0.2.4/BlinkDive-0.2.4-macOS-arm64.zip) is for Apple silicon. Extract it and move `BlinkDive.app` to Applications. The [Windows ZIP](https://github.com/byte271/BlinkDive/releases/download/v0.2.4/BlinkDive-0.2.4-Windows-x64.zip) includes the x64 runtime. Extract the whole folder before starting `BlinkDive.exe`.

**macOS 14+** — one command clones, builds, signs, installs, and launches:

```sh
curl -fsSL https://raw.githubusercontent.com/byte271/BlinkDive/main/install.sh | bash
```

> Tip: run `./scripts/sign-cert.sh` once before `./scripts/build.sh` to create a local `"BlinkDive Dev"` code-signing certificate in your Login Keychain so macOS preserves Accessibility and Screen Recording grants across rebuilds.

**Windows 10 (2004+) / 11 x64** — self-contained single-file release, pure-black Settings UI, Codex Live, and InstaBox GPU pairing: [Windows guide →](Windows/README.md)

**iPhone (iOS 17+)** — use the [iOS guide](iOS/README.md) to sign the app and its companion Runner with your Apple development certificate. Install both from the same release for cross-app control.

**Local task experience** — BlinkDive learns from verified visible outcomes and observed failures, retains only local fingerprints and counts, and uses them as a bounded prior for future desktop plans. Turn learning off or clear it in Settings → Voice & control → Personalization & memory. See [experience learning and its limitations](docs/desktop-experience.md).

**InstaBox on Windows and macOS** — [Connect an existing GPU or deploy Laya + ASR on an L4](docs/INSTABOX_REMOTE_SETUP.md).

## First run

1. Complete the desktop setup guide before using the command bar. Desktop setup opens in English. Use **EN / 繁 / 简** in the upper right to change languages. The welcome animation demonstrates typing and voice control, then shows how to reopen or quit the app. The shortcut page highlights your selected keys.
2. Check permissions. Allow microphone access if you plan to speak. On macOS, grant **Accessibility** and **Screen Recording** when ready to control another app, then reopen BlinkDive if prompted.
3. Configure a model if you need autonomous planning, or choose the local-only setup path. Choose whether BlinkDive may read your [local Codex login](docs/Models.md#codex-credentials-and-privacy). **Detected · not read** means it found the file by checking for its existence. You can skip this step and still use local commands.
4. Choose a shortcut and finish setup to open the command bar. Closing the bar keeps BlinkDive in the menu bar on Mac or the system tray on Windows. Use the bird icon to reopen it or choose **Quit BlinkDive**.
5. Open the [Appearance example](Benchmarks/Appearance.html) in your browser, summon the bar and enter `Find Settings`. The pointer marks the match. Try `Click Settings` to select it.

### Desktop controls

During active AI control, BlinkDive locks physical keyboard and mouse input. The screen edge glows blue and a rounded AI pointer tracks actions by default. Moving the mouse shows a reminder. Press **Space** once to pause, restore your pointer and take over. The glow changes to amber. Use **Resume** to return control or **Esc** to stop an active task. Space works normally while paused or idle.

The pause key is separate from the shortcut that opens the bar. In Settings, choose **Space**, **Pause** (F15 on Mac), **F8**, **F9** or **F6**. With local observation enabled, BlinkDive can summarize window switches and filtered visible changes for the next planning request after you resume. [Learn what the planner receives](docs/Models.md#pause-and-resume).

| Action | macOS | Windows |
| --- | --- | --- |
| Show or hide the command bar | <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>Space</kbd> | <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>Space</kbd> |
| Start or stop voice | <kbd>⌘</kbd> <kbd>D</kbd> | <kbd>Ctrl</kbd> + <kbd>D</kbd> |
| Confirm a preview | <kbd>⌘</kbd> <kbd>Return</kbd> | <kbd>Ctrl</kbd> + <kbd>Enter</kbd> |
| Open Settings | <kbd>⌘</kbd> <kbd>,</kbd> | <kbd>Ctrl</kbd> + <kbd>,</kbd> |
| Pause active control | <kbd>Space</kbd> | <kbd>Space</kbd> |
| Stop immediately | <kbd>Esc</kbd> | <kbd>Esc</kbd> |

**Guide mode** highlights targets and leaves your pointer and keyboard available. **Slow pointer** makes each pointer movement easier to follow. When a target is unclear, BlinkDive can ask for more detail.

For a continuous keyboard task on Windows, try [playing 2048 with Laya](Windows/README.md#play-2048-with-laya).

### Desktop updates

Use **Check for updates** in Settings to check the [latest stable GitHub release](https://github.com/byte271/BlinkDive/releases/latest). The updater skips drafts, prereleases and the old preview tags `v0.4.1` and `v0.4.2`. Installation requires a matching entry in `SHA256SUMS`. If verification fails, keep your current installation and check the release assets. iPhone packages require manual signing and installation.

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
| `Launch Safari` / `Open Chrome` / `打開瀏覽器` | Open or switch to a matching installed app (English & Chinese). |
| `Open example.com` | Open a validated web address. |
| `Click` / `Double click` / `Right click` | Use the current pointer position after preview. |
| `Click point 500 250 for Blue square` | Coordinate-normalized visual click. |
| `Drag point 100 200 to 800 700 for File icon` | Guarded visual drag. |
| `Save routine X: Click A then click B` / `Run routine X` | Save and replay per-app recipes with revalidation (macOS). |
| `Turn on notifications` | Propose a click only if the checkbox is off. |
| `Follow Target for 10 seconds` | Click the control each time it settles elsewhere. |

Use the full visible label for OCR-only text. For repeated labels add `leftmost`, `rightmost`, `topmost` or `bottommost`.

### Sequences

> Click Settings then click Dark then verify Dark mode enabled

The chain runs as one task. Between clicks the next label must appear in the same window and hold its position across two readings. <kbd>Esc</kbd> stops the task. The [Appearance example](Benchmarks/Appearance.html) is a safe playground.

<details>
<summary><strong>Dictation and spoken corrections</strong></summary>

Press <kbd>⌘</kbd> <kbd>D</kbd> (macOS) / <kbd>Ctrl</kbd> + <kbd>D</kbd> (Windows) or click the microphone in the bar.

- **macOS & iOS**: Predictive on-device streaming via the bundled Earlybird-29M engine emits each word as you finish it, with per-word confidence deciding when a transcript must be reviewed first. Remote speech options send audio to the chosen service. On macOS, GPU speech uses the connected InstaBox tunnel. With **Act while speaking** on, a finished clause such as `Open Chrome` starts while you are still saying `then open apple.com`. Measured end to end (`scripts/validate-voice-pipeline.sh`): a low-regret command with confirmation off starts executing ~250 ms after speech ends, and the confirmation path submits in ~500 ms.
- **Windows**: Choose **BlinkDive Live (Local)** (offline Whisper + local speech), **Codex Live (ChatGPT Voice)** (full-duplex open-mic streaming), or **Gemini Live**. Continuous conversation keeps the microphone open across replies and actions so you can interrupt, steer, or say `stop`.

Say `Click Save, actually… Print` — the first preview is discarded at the correction, and a correction during confirmation cancels the pending click. Words after `Type` are literal.

</details>

<details>
<summary><strong>Blue square demo and benchmarks</strong></summary>

```sh
open "file://$PWD/Benchmarks/Reaction.html#visual"
```

Say `Follow blue square for 20 seconds` to start the tracking task. Each click moves the square. BlinkDive finds its new position and clicks again. The page downloads per-hit latency JSON for repeatable comparisons. [All benchmarks →](docs/benchmarks/)

</details>

## Connect a model

Optional. Open **Settings… → Models** to connect a single active model across voice and desktop control:

- **ChatGPT**: Direct OAuth browser sign-in (or Codex CLI) — no API key required. BlinkDive may also reuse a Codex login already on this computer, but only after you accept the privacy statement. Those tokens stay in the local Keychain / DPAPI and are never uploaded to BlinkDive.
- **InstaBox GPU** — Open **Settings → Models → InstaBox** and expand **Configure** on Windows. Install the CLI, sign in and refresh. Choose **Connect** for an existing server or **Deploy & connect** to install the selected tier on a GPU. **Install selected model** downloads weights for later deployment. [Setup, voice and troubleshooting](docs/INSTABOX_REMOTE_SETUP.md).
- **300+ Providers**: OpenAI, Anthropic, Google Gemini, OpenRouter, DeepSeek, Qwen/DashScope, Ollama, LM Studio, TypeSafe Jev, and custom JSON adapters. API keys are encrypted locally (macOS Keychain / Windows DPAPI). [Configuration details →](docs/Models.md)
- **Codex & Agent MCP**: Register BlinkDive as a local stdio MCP server from **Settings → Connections → Add to Codex** (compatible with Codex CLI, Claude Desktop, Cursor, and VS Code).

## Build from source

**macOS:**

```sh
git clone https://github.com/byte271/BlinkDive.git
cd BlinkDive
./scripts/sign-cert.sh   # optional: stable local cert for TCC grants
./scripts/build.sh
open dist/BlinkDive.app
```

**Windows:**

```powershell
dotnet test Windows/LiveReplay.Tests -c Release
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
./scripts/publish-windows.ps1
```

`swift test` runs the macOS core suite; `swift run -c release DiveReplay` runs the portable replay; `dotnet test` runs the Windows test suites. See the [verification guide](docs/Verification.md) for live window tests, `--smoke-test`, `--settings-audit`, and timing traces.

## Acknowledgements

Compute sponsored by [InstaBox](https://instabox.sh) · Community on [LINUX DO](https://linux.do/)

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for the original MIT terms covering code from earlier previews.
