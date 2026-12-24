<p align="center">
  <img src="../docs/media/icon.png" width="96" alt="">
</p>

<h1 align="center">BlinkDive for Windows</h1>

<p align="center">
  <strong>Control the window in front of you with a sentence.</strong><br>
  Speak or type in English or Chinese. Find a control or run a command directly.
</p>

<p align="center">
  <a href="#get-started"><strong>Get started</strong></a> &thinsp;·&thinsp;
  <a href="#voice">Voice</a> &thinsp;·&thinsp;
  <a href="#models-and-instabox-gpu">Models &amp; InstaBox GPU</a> &thinsp;·&thinsp;
  <a href="#codex-and-mcp">Codex &amp; MCP</a> &thinsp;·&thinsp;
  <a href="#build-and-test">Build</a> &thinsp;·&thinsp;
  <a href="../README.md">macOS</a>
</p>

<p align="center">
  <a href="https://linux.do/"><img src="../docs/media/linux-do.svg" align="absmiddle" width="90" height="32" alt="LINUX DO community"></a>
</p>

<p align="center">
  <sub>Compute sponsored by</sub><br>
  <a href="https://instabox.sh"><img src="../docs/media/instabox.svg" align="absmiddle" width="96" height="32" alt="InstaBox — Compute Sponsor"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../docs/media/windows-confirm-dark.png">
    <img src="../docs/media/windows-confirm-light.png" width="464" alt="Windows command bar with Click Settings ready to confirm or stop">
  </picture>
</p>

BlinkDive lives in the Windows system tray. It locates controls with Windows UI Automation, reads visible text with local WinRT OCR, and aligns visual targets across mixed-DPI monitors. Direct commands work offline. Connect **ChatGPT**, your own encrypted **InstaBox GPU**, or any of **300+ AI providers** for autonomous multi-step control, visual grounding, questions, and hands-free voice — or send commands from a [paired iPhone](#pair-an-iphone).

## Get started

**Windows 11 or Windows 10 version 2004 and later, x64.** Extract the self-contained Windows x64 ZIP from the [latest stable release](https://github.com/byte271/BlinkDive/releases/latest) to a permanent folder or [build it from source](#build-and-test). Run `BlinkDive.exe` as a regular user (no `.NET` runtime installation required). Look for the bird in the system tray, including the hidden icons menu.

On first launch the welcome demo opens in English. Use **EN / 繁 / 简** at the top right to switch languages. Watch the example command, microphone and tray animation. It sends no input and does not start recording. Verify microphone input or explicitly choose keyboard-only mode, review the optional Codex permission, and register your global shortcut. The illustrated keyboard highlights the chosen keys. Test and save a model connection or explicitly skip model setup. Finish the required setup checks to open the command bar. Replay it from **Settings → General → Onboarding guide**. Close the bar to hide it, then use the bird in the system tray to reopen it or choose **Quit BlinkDive**.

**Detected · not read** means the local Codex login file exists. Choose **Allow local Codex read** to use it for ChatGPT planning and answers or **Skip / keep local** to continue with local commands. Codex Voice has a separate audio permission. Review your choice later in **Settings → Models**. [Privacy details](../docs/Models.md#codex-credentials-and-privacy)

Before extracting the [latest release](https://github.com/byte271/BlinkDive/releases/latest), verify the Windows ZIP against `SHA256SUMS`. **Check for updates** in Settings uses the latest stable release and stops installation if the checksum is missing or incorrect.

Try a two-click task in a browser. Clone the repository and open [Benchmarks/Appearance.html](../Benchmarks/Appearance.html) from disk.

1. Keep the example in front and press <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>Space</kbd>. Type `Find Settings` and press <kbd>Enter</kbd>. A ring marks the button for five seconds. The page should still say **No clicks**.
2. Open the bar again and paste the command below. Press <kbd>Enter</kbd> to submit the sequence.

   > Click Settings then click Dark then verify Dark mode enabled

3. If the sequence opens a preview, **Ctrl+Enter** runs it. BlinkDive clicks Settings, waits for Dark to appear and settle, then clicks it and checks the result. Look for **2 received · Settings → Dark** on the page.

When a preview appears, it shows the target process and a countdown. For `Type`, check the highlighted editor. Press <kbd>Esc</kbd> once to stop. Editing the command or switching windows cancels the preview.

### New in v0.2.4
- First-run setup verifies required configurations, with explicit keyboard-only and model-skip options.
- Export and import local `.bdive` experience backups on the same operating system; incompatible or damaged archives cannot replace the active experience.
- Reset BlinkDive in Settings to remove app-owned data and restart onboarding after confirmation. Other apps, OS privacy grants, documents, and cloud resources are not changed.
- Improved slow scrolling, cancellation, and protection against duplicate text dispatch. See the [v0.2.4 release notes](https://github.com/byte271/BlinkDive/releases/tag/v0.2.4) for verification and limits.

### New in v0.2.3
- Complete the setup guide before opening the command bar. Local-only setup is available without a provider.
- Say `switch to second monitor` or `click Project Report on display 2` to scope a request. Display 2 must actually exist; point clicks are rejected in monitor gaps.
- A spoken, uniquely close control name can be proposed for review when exact matching fails. It is never used as an unreviewed replacement for a sensitive or numeric target.
- Qwen3-VL sends a current-window image with separate control IDs and relative coordinates; BlinkDive rejects stale image-dependent clicks.
- [Task experience](../docs/desktop-experience.md) stays local and biases future candidate rankings only. Disable or clear it under Personalization & memory. Incremental speaking/acting is experimental; wait for the complete command when precision matters.

## Commands

| Try this | What happens |
| --- | --- |
| `Find Downloads tab` | Looks for a named tab, then tries visible text using local OCR. You can also specify a button or link. |
| `Find Show hints checkbox` | Looks for a named checkbox or a square outline beside its caption. |
| `Find sliders icon` or `Find stop icon` | Highlights a pair of horizontal sliders or a solid square inside a button. |
| `Click Save, actually click Print` | The preview follows the correction to Print. |
| `Turn on Notifications` | Checks the checkbox state before changing it. |
| `Type hello` | Sends text to the focused editable field (password fields are excluded; limit 128 UTF-16 units). |
| `Scroll down` / `向下滾動` | Scrolls at the center of the active window (English & Chinese). |
| `Open Chrome` / `打開瀏覽器` | Launches or brings the matching installed desktop app to the foreground. |
| `Follow blue square for 5 seconds` | Tracks and clicks the square as it settles in the [reaction test](../Benchmarks/Reaction.html#visual). |

Visual hints only draw a ring. Use exact visible labels for direct clicks, or connect a Vision-capable model (such as ChatGPT or InstaBox Qwen3-VL) for natural-language multi-step goals.

| Shortcut | Action |
| --- | --- |
| <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>Space</kbd> | Show or hide the command bar (fallback: <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>B</kbd> or click the tray icon) |
| <kbd>Ctrl</kbd> + <kbd>D</kbd> | Start or stop voice listening |
| <kbd>Enter</kbd> | Submit the command |
| <kbd>Ctrl</kbd> + <kbd>Enter</kbd> | Confirm a preview |
| <kbd>Ctrl</kbd> + <kbd>,</kbd> | Open Settings |
| <kbd>Space</kbd> | Pause active AI control and take over |
| <kbd>Esc</kbd> | Stop the active task |

### Take over a task

During AI control, physical keyboard and mouse input is locked. Look for the blue screen edge and rounded AI pointer. Moving the mouse displays a reminder. Press **Space** once to pause. The edge turns amber, your cursor returns and you can type normally. Choose **Resume** to lock input again and continue. **Guide mode** leaves your cursor and keyboard available.

In Settings, **Pause & take over key** also accepts **Pause**, **F8**, **F9** and **F6**. You can disable [local observation while paused](../docs/Models.md#pause-and-resume).

### Play 2048 with Laya

1. Connect [Laya](../docs/INSTABOX_REMOTE_SETUP.md) and open [2048](https://play2048.co/) in Chrome. Keep the standard light 4×4 board centered, fully visible and free of pop-ups.
2. With the game in front, tell BlinkDive **“Play 2048 in Google Chrome using the arrow keys.”** Use this English phrase to select continuous play. In Guide mode you get a suggested move.
3. Laya confirms the task. BlinkDive then evaluates possible moves locally from visible pixels and sends one arrow at a time. Each move must match a predicted slide and a new tile. Reaching 2048 ends the task with **You won! Reached 2048.**

The loop stops if the window or title changes, if it cannot verify the board after retries, or when there are no moves left. If a layout or overlay interferes, make the game visible again and repeat the command. Results vary with tile placement.

## Settings UI, Language & Christmas DIY

Right-click the tray bird or press **Ctrl+,** in the command bar to open Settings. Use **Ctrl+1** through **Ctrl+5** to switch sections. **Ctrl+F** searches all providers and models. Press **Down** to browse results, **Enter** to open a provider, or **Esc** to go back.

**General** offers light, charcoal dark, and system themes, English and Chinese interface options, icon colors, and optional seasonal artwork. You can also turn animations off or replay the setup guide. Use **Status** to check integrations.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../docs/media/windows-settings-dark.png">
    <img src="../docs/media/windows-settings-light.png" width="760" alt="BlinkDive Windows Settings — Models page showing ChatGPT, InstaBox GPU, and 300+ providers">
  </picture>
</p>

Clear local commands run directly by default. Sensitive actions such as Send, Delete and Pay still require review. **Guide mode** highlights targets without clicking, typing or scrolling.

## Voice

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../docs/media/windows-listening-dark.png">
    <img src="../docs/media/windows-listening-light.png" width="464" alt="BlinkDive listening with an audio level indicator and a stop button">
  </picture>
</p>

Open **Settings → Voice** to choose your voice engine:

| Engine | How it works |
| --- | --- |
| **BlinkDive Live (Local)** | Use local speech or offline Whisper. With an ASR model loaded, **Use GPU speech recognition for BlinkDive Live** sends voice segments through the InstaBox tunnel. Restart voice after switching. |
| **Codex Live (ChatGPT Voice)** | Connects BlinkDive's full-duplex open-mic pipeline to your ChatGPT voice session for low-latency, high-accuracy bilingual transcription. Includes one-click Codex CLI installation if missing. |
| **Gemini Live** | Stores your Gemini API key with Windows DPAPI and streams voice to Gemini for fast transcription and review. |

- **Continuous conversation**: Keeps the microphone open across replies and actions so you can interrupt, answer questions mid-task, refine targets while the agent works, or say `stop` / `停止` (or press <kbd>Esc</kbd> once) to halt.
- **Offline Whisper**: Choose `Small` (recommended), `Large-v3-Turbo`, `Base`, or `Tiny` under **Settings → Voice → Offline Whisper** and download once for offline English + Chinese speech recognition.

## Models and InstaBox GPU

Open **Settings → Models**. BlinkDive maintains **one active model** as the single source of truth across voice and screen control:

### 1. ChatGPT (Direct OAuth)
Click **Sign in** next to **ChatGPT** to sign in directly in your browser — no Codex CLI or API key required. Switch ChatGPT models anytime from the active model bar at the top of **Models**.

### 2. InstaBox GPU

Open **Settings → Models → InstaBox → Configure**. Choose **Install CLI** if needed, then **Sign in** and **Refresh**. Choose **Connect** for an existing server. For a fresh installation, select **Laya + ASR** and **Deploy & connect** on your Linux GPU. **Create, deploy & connect** provisions a separate billable machine.

- **Laya + ASR** uses System One for desktop choices and Qwen3-ASR for speech. Laya receives control labels and context without screenshots. Choose a Qwen3-VL tier for visual tasks.
- **Install selected model** downloads weights to the GPU. Only loaded desktop models have a usable **Use** button. To load a different tier, disconnect and use **Deploy & connect**. This restarts the server.
- **Disconnect** closes the SSH tunnel. Check the machine status in InstaBox. It may keep running until it stops or auto-pauses.
- See the [InstaBox setup guide](https://github.com/byte271/BlinkDive/blob/main/docs/INSTABOX_REMOTE_SETUP.md) for the deployment and advanced pairing steps.

For Qwen3-VL servers only, the repository also includes a PowerShell launcher. For Laya, use **Connect** in the app because this script sets a chat-completions endpoint.

```powershell
.\scripts\start-blinkdive-remote.ps1 -BoxName <your-sandbox-name>
```

### 3. 300+ Providers (models.dev Directory)
Search and filter 300+ bundled AI providers (OpenAI, Anthropic, Google Gemini, OpenRouter, DeepSeek, xAI, Groq, Mistral, Alibaba DashScope/Qwen, Moonshot/Kimi, Zhipu/GLM, SiliconFlow, Together, Fireworks, Ollama, LM Studio, TypeSafe Jev, and custom endpoints) in the flat virtualized table, with one-click **Sync catalog** refresh. Every API key is encrypted locally with Windows DPAPI.

You can also configure a fallback OpenAI-compatible endpoint via environment variables:

| Variable | Value |
| --- | --- |
| `BLINKDIVE_CHAT_URL` | Full Chat Completions URL (HTTPS for remote servers; HTTP allowed on loopback) |
| `BLINKDIVE_MODEL` | Model ID served by the endpoint |
| `BLINKDIVE_API_KEY` | Optional bearer token supplied through the process environment |

### Autonomous Visual Grounding & Anti-Loop Protection
When running multi-step visual goals (`VisionAgentLoop`), BlinkDive injects its pure-English grounding skill ([`skills/blinkdive-grounding/SKILL.md`](../skills/blinkdive-grounding/SKILL.md)), annotates targets with Set-of-Mark overlays using per-monitor DPI coordinates, exposes `[SELECTED]` control state via UI Automation, and enforces programmatic circuit breakers against repeat clicks on already-selected cards, scroll edges, and consecutive no-change steps.

### TypeSafe Jev
Open **Settings → Models**, search **TypeSafe Jev**, enter your TypeSafe API key (stored with Windows DPAPI, or set `TYPESAFE_API_KEY`), and choose **Use TypeSafe Jev**. Jev selects one visible control for a `Task` using `jev-1.14.0` without sending screenshots. [How Jev selection works →](../docs/Models.md#typesafe-jev)

## Codex and MCP

Open **Settings → Connections** to integrate BlinkDive with external coding agents:

| Action | What it connects | Try it |
| --- | --- | --- |
| **Models → ChatGPT → Sign in** | Direct browser OAuth with your ChatGPT account (also supports Codex CLI sessions). | `Ask How do I switch themes?` then `Follow up Give me a shorter version` |
| **Connections → Add to Codex** | Registers `BlinkDive.exe --mcp` as a local stdio MCP server and copies a ready-to-paste starter prompt. | Start a new Codex session and paste the starter prompt. |

### Autonomous MCP session (Windows)

`BlinkDive.exe --mcp` exposes seven strict-schema stdio MCP tools plus the `blinkdive://commands` resource guide:

| Tool | Purpose |
| --- | --- |
| `session_manage` | `start` / `status` / `end` a one-time user-authorized control session (`desktop` or single `window` scope, optional TTL and reason). While active, a non-activating badge shows remaining time and **Stop**. |
| `list_windows` | List visible top-level non-cloaked desktop windows (excluding BlinkDive processes). |
| `select_window` | Restore, focus, and select a target window by `hwnd` or title/process `match`. |
| `launch_app` | Launch or switch to an app (e.g. `chrome`, `edge`, `firefox`, `notepad`, `explorer`) and optionally open an `http`/`https` URL. |
| `observe_window` | Capture window metadata, UIA controls, optional OCR text, and optional PNG screenshot without stealing focus. |
| `desktop_action` | Run `Click`, `Press` (e.g. `Ctrl+L`, `Ctrl+T`, `Enter`), `Type`, `Scroll`, `Open <url>`, `Click point <x> <y>`, or sequences. Returns before/after frame-diff verification (`screenChanged`, `pixelDiffPercent`, `titleBefore`, `titleAfter`, `verified`, `reason`). |
| `action_status` | Read session state, latest verification result, and bounded recent action history. |

Without an active session, `desktop_action` falls back to the manual `Preview` / `Confirm` dialog (tracking `HWND` + `PID`). Claude Desktop, Cursor, and VS Code can also launch `BlinkDive.exe --mcp` over stdio using an absolute executable path.

## Pair an iPhone

1. Connect both devices to the same private Wi-Fi network. Open **Settings → Connections → Pair iPhone** and pick your PC's Wi-Fi address.
2. Scan the QR code in BlinkDive on iPhone. Keep the code private.
3. Review incoming commands on the PC. Pairing lasts up to 24 hours; click **Disconnect** or quit BlinkDive to revoke it immediately.

## Build and test

Install the [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0) on Windows. From the repository root in PowerShell:

```powershell
dotnet test Windows/LiveReplay.Tests -c Release
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
./scripts/publish-windows.ps1
```

`scripts/publish-windows.ps1` builds a compressed self-contained single-file `win-x64` release (`dist/windows-<version>/BlinkDive-<version>-Windows-x64.zip`, using the project version), runs `--smoke-test` (including all Settings tabs and Dark ↔ Light theme switching) and verifies `wpfgfx_cor3.dll` and `PresentationNative_cor3.dll` load cleanly. Quit any running tray instance first to include the clean launch check without `dotnet` on `PATH`. You can also capture full Settings screenshots across both themes via:

```powershell
BlinkDive.exe --settings-audit ./audit-out
```

Startup and unhandled errors are written to `%LOCALAPPDATA%\BlinkDive\logs\startup.log`.

### Windows vs. macOS: one clickable test, no model

Open [the Windows parity fixture](../Benchmarks/WindowsParity.html) in a desktop browser. In BlinkDive enter `Local task Click Settings then click Dark then verify Dark mode enabled`. The fixture counts real page clicks across `Standard`, `Slow`, `Duplicate`, `Premature result`, and `Hover changes target` cases, including mixed 100%/150% DPI scaling.
