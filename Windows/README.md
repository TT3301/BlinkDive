<p align="center">
  <img src="../docs/media/icon.png" width="96" alt="">
</p>

<h1 align="center">BlinkDive for Windows</h1>

<p align="center">
  <strong>Control the window in front of you with a sentence.</strong><br>
  Speak or type in English or Chinese. Check the highlighted target. Confirm with a keystroke.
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

**Windows 11 or Windows 10 version 2004 and later, x64.** Extract the self-contained release ZIP (`BlinkDive-0.2.0-Windows-x64.zip`) to a permanent folder or [build it from source](#build-and-test). Run `BlinkDive.exe` as a regular user (no `.NET` runtime installation required). Look for the bird in the system tray, including the hidden icons menu.

On first launch, BlinkDive walks through a quick onboarding guide (microphone check, speech engine selection, and permission check). You can replay it anytime from **Settings → General → Onboarding guide**.

Try a two-click task in a browser. Clone the repository and open [Benchmarks/Appearance.html](../Benchmarks/Appearance.html) from disk.

1. Keep the example in front and press <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>Space</kbd>. Type `Find Settings` and press <kbd>Enter</kbd>. A ring marks the button for five seconds. The page should still say **No clicks**.
2. Open the bar again and paste the command below. Press <kbd>Enter</kbd> to preview the first target and the sequence.

   > Click Settings then click Dark then verify Dark mode enabled

3. Choose **Confirm** or press <kbd>Ctrl</kbd> + <kbd>Enter</kbd> within 12 seconds. BlinkDive clicks Settings, waits for Dark to appear and settle, then clicks it and checks the result. Look for **2 received · Settings → Dark** on the page.

The preview shows the target process and a countdown. For `Type`, check the highlighted editor. Press <kbd>Esc</kbd> to stop. Editing the command or switching windows cancels the preview.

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
| <kbd>Enter</kbd> | Submit the command for preview |
| <kbd>Ctrl</kbd> + <kbd>Enter</kbd> | Confirm a preview |
| <kbd>Ctrl</kbd> + <kbd>,</kbd> | Open Settings |
| <kbd>Esc</kbd> | Stop the agent immediately |

## Settings UI, Language & Christmas DIY

Right-click the tray bird or press **Ctrl+,** in the command bar to open Settings. Use **Ctrl+1** through **Ctrl+5** to switch sections. **Ctrl+F** searches all providers and models. Press **Down** to browse results, **Enter** to open a provider, or **Esc** to go back.

**General** offers light, charcoal dark, and system themes, English and Chinese interface options, icon colors, and optional seasonal artwork. You can also turn animations off or replay the setup guide. Use **Status** to check integrations.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../docs/media/windows-settings-dark.png">
    <img src="../docs/media/windows-settings-light.png" width="760" alt="BlinkDive Windows Settings — Models page showing ChatGPT, InstaBox GPU, and 300+ providers">
  </picture>
</p>

**Confirm before running** is on by default. Turning it off lets direct commands run immediately while sensitive actions (Send, Delete, Pay) and uncertain speech still require review. Turn on **Guide mode** to highlight and review without clicking, typing, or scrolling.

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
| **BlinkDive Live (Local)** | Prefers the downloaded offline Whisper model (English + 中文), then an optional connected ASR endpoint (e.g. InstaBox `Qwen3-ASR-1.7B`), then Windows Speech. Audio stays local by default. |
| **Codex Live (ChatGPT Voice)** | Connects BlinkDive's full-duplex open-mic pipeline to your ChatGPT voice session for low-latency, high-accuracy bilingual transcription. Includes one-click Codex CLI installation if missing. |
| **Gemini Live** | Stores your Gemini API key with Windows DPAPI and streams voice to Gemini for fast transcription and review. |

- **Continuous conversation**: Keeps the microphone open across replies and actions so you can interrupt, answer questions mid-task, refine targets while the agent works, or say `stop` / `停止` (or press <kbd>Esc</kbd>) to halt immediately.
- **Offline Whisper**: Choose `Small` (recommended), `Large-v3-Turbo`, `Base`, or `Tiny` under **Settings → Voice → Offline Whisper** and download once for offline English + Chinese speech recognition.

## Models and InstaBox GPU

Open **Settings → Models**. BlinkDive maintains **one active model** as the single source of truth across voice and screen control:

### 1. ChatGPT (Direct OAuth)
Click **Sign in** next to **ChatGPT** to sign in directly in your browser — no Codex CLI or API key required. Switch ChatGPT models anytime from the active model bar at the top of **Models**.

### 2. InstaBox GPU

In **Settings → Models → InstaBox → Configure**, sign in and refresh the machine list. Choose **Connect** for an existing BlinkDive server. Use **Deploy & connect** to install and start a selected tier on a GPU.

- **Laya + ASR** uses System One for desktop choices and Qwen3-ASR for speech. Laya receives control labels and context without screenshots. Choose a Qwen3-VL tier for visual tasks.
- **Install selected model** downloads weights to the GPU. Only loaded desktop models have a usable **Use** button. Speech recognition runs separately.
- **Disconnect** closes the SSH tunnel. The machine continues running until stopped in InstaBox.
- See the [InstaBox setup guide](../docs/INSTABOX_REMOTE_SETUP.md) for the deployment and advanced pairing steps.

To launch from PowerShell with a session-scoped loopback tunnel:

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

`scripts/publish-windows.ps1` builds a compressed self-contained single-file `win-x64` release (`dist/windows-0.2.0/BlinkDive-0.2.0-Windows-x64.zip`), runs an 8-check `--smoke-test` (including all Settings tabs and Dark ↔ Light theme switching) plus a clean-environment black-box launch check with no `dotnet` on `PATH`, and verifies `wpfgfx_cor3.dll` and `PresentationNative_cor3.dll` load cleanly. You can also capture full Settings screenshots across both themes via:

```powershell
BlinkDive.exe --settings-audit ./audit-out
```

Startup and unhandled errors are written to `%LOCALAPPDATA%\BlinkDive\logs\startup.log`.

### Windows vs. macOS: one clickable test, no model

Open [the Windows parity fixture](../Benchmarks/WindowsParity.html) in a desktop browser. In BlinkDive enter `Local task Click Settings then click Dark then verify Dark mode enabled`. Review and confirm once. The fixture counts real page clicks across `Standard`, `Slow`, `Duplicate`, `Premature result`, and `Hover changes target` cases, including mixed 100%/150% DPI scaling.
