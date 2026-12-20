<p align="center">
  <img src="../docs/media/icon.png" width="96" alt="">
</p>

<h1 align="center">BlinkDive for Windows</h1>

<p align="center">
  <strong>Control the window in front of you with a sentence.</strong><br>
  Speak or type in English or Chinese. Check the highlighted target. Confirm with a keystroke.
</p>

<p align="center">
  <a href="#get-started"><strong>Get started</strong></a> &ensp;
  <a href="#commands">Commands</a> &ensp;
  <a href="#voice">Voice</a> &ensp;
  <a href="#codex-and-mcp">Codex and MCP</a> &ensp;
  <a href="#build-and-test">Build</a> &ensp;
  <a href="../README.md">macOS</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../docs/media/windows-confirm-dark.png">
    <img src="../docs/media/windows-confirm-light.png" width="464" alt="Windows command bar with Click Settings ready to confirm or stop">
  </picture>
</p>

BlinkDive lives in the Windows system tray. It finds controls with Windows UI Automation and reads visible text with local OCR. Direct commands work offline. Connect [Codex](#codex-and-mcp) or a [compatible model](#compatible-models) for questions and task planning, or send a command from a [paired iPhone](#pair-an-iphone).

## Get started

**Windows 11 or Windows 10 version 2004 and later, x64.** Extract the Windows preview to a permanent folder or [build it from source](#build-and-test). Run `BlinkDive.exe` as a regular user. Look for the bird in the system tray, including the hidden icons menu.

Try a two-click task in a browser. Clone the repository and open [Benchmarks/Appearance.html](../Benchmarks/Appearance.html) from disk.

1. Keep the example in front and press <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>Space</kbd>. Type `Find Settings` and press <kbd>Enter</kbd>. A ring marks the button for five seconds. The page should still say **No clicks**.
2. Open the bar again and paste the command below. Press <kbd>Enter</kbd> to preview the first target and the sequence.

   > Click Settings then click Dark then verify Dark mode enabled

3. Choose **Confirm** or press <kbd>Ctrl</kbd> + <kbd>Enter</kbd> within 12 seconds. BlinkDive clicks Settings, waits for Dark to appear and settle, then clicks it and checks the result. Look for **2 received · Settings → Dark** on the page.

The preview shows the target process and a countdown. For `Type`, check the highlighted editor. Press <kbd>Esc</kbd> to stop. Editing the command or switching windows cancels the preview. If you stop partway through a sequence, check which clicks the app already received before trying again.

## Commands

| Try this | What happens |
| --- | --- |
| `Find Downloads tab` | Looks for a named tab, then tries the visible text using local OCR. You can also specify a button or link. |
| `Find Show hints checkbox` | Looks for a named checkbox or a square outline beside its caption. |
| `Find sliders icon` or `Find stop icon` | Highlights a pair of horizontal sliders or a solid square inside a button. |
| `Click Save, actually click Print` | The preview follows the correction to Print. |
| `Turn on Notifications` | BlinkDive checks the checkbox state before changing it. |
| `Type hello` | Sends text to the focused editable field. Password fields are excluded. The limit is 128 UTF-16 units. |
| `Scroll down` | Scrolls at the center of the window. |
| `Follow blue square for 5 seconds` | Tracks and clicks the square as it settles in the [reaction test](../Benchmarks/Reaction.html#visual). |

Visual hints only draw a ring. Similar shapes can be ambiguous, and OCR can miss small text. Use the exact visible label for clicks.

A sequence can click up to six distinct labels in one window. Each later target must appear after the previous click. Keep the window and controls visible, especially when moving between displays with different scaling. If the review panel cannot fit beside a target, move or resize the window and preview again.

| Shortcut | Action |
| --- | --- |
| <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>Space</kbd> | Show or hide the bar. If Windows has reserved this shortcut, try <kbd>Ctrl</kbd> + <kbd>Alt</kbd> + <kbd>B</kbd> or click the tray icon. |
| <kbd>Ctrl</kbd> + <kbd>D</kbd> | Start dictation in the bar |
| <kbd>Enter</kbd> | Submit the command for preview |
| <kbd>Ctrl</kbd> + <kbd>Enter</kbd> | Confirm a preview |
| <kbd>Ctrl</kbd> + <kbd>,</kbd> | Open Settings from the bar |
| <kbd>Esc</kbd> | Stop |

Right-click the bird and choose **Settings…** to adjust the theme, tray icon, animations and spoken answers. **Confirm before running** is on by default. Turning it off lets direct commands run on submission or final dictation. Uncertain speech, phone requests, MCP actions and `Task` plans still require review. Choose **Quit** from the tray menu to exit.

## Voice

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../docs/media/windows-listening-dark.png">
    <img src="../docs/media/windows-listening-light.png" width="464" alt="BlinkDive listening with an audio level indicator and a stop button">
  </picture>
</p>

Install the **English (United States)** speech pack and allow desktop apps to use the microphone in Windows privacy settings. If several microphones are connected, select the default input under **Settings → System → Sound** before starting dictation.

In **Settings → General → Live**, choose **BlinkDive Live** or **Gemini Live**. BlinkDive Live keeps audio on this PC. Only a locally dictated action can reopen the microphone during execution. Speaking can pause the next action. The bar accepts a correction for up to five seconds after a pause; silence does not resume a command. Typed, edited, iPhone and MCP actions do not start listening. Sensitive labels such as Send, Delete, Publish or Subscribe still wait for confirmation even in direct mode. If you move the pointer, the click stops.

Gemini Live uses a key kept in memory and sends microphone audio to Google only after setup succeeds. The first completed transcript closes the microphone. Review the words, press Enter to preview, and confirm any action. No model tool calls are executed from this audio session. Screenshots stay on this PC.

Open the bar, press <kbd>Ctrl</kbd> + <kbd>D</kbd> and say “Click Settings.” A partial transcript can highlight a control as you speak. If BlinkDive asks you to check the words, edit the transcript and press <kbd>Enter</kbd> to preview. You can always type the same command.

## Codex and MCP

Install [Codex CLI](https://developers.openai.com/codex/cli/) on your PATH and restart BlinkDive. Open **Settings…** and choose the direction you need.

| Button | What it connects | Try it |
| --- | --- | --- |
| **Models → Codex → Connect Codex** | BlinkDive uses your CLI login. Sign in through Codex if prompted, then choose **Codex default** or an available model. | `Ask How do I switch themes?` then `Follow up Give me a shorter version` |
| **Connections → Add to Codex** | Registers this executable as a local MCP server. | Start a new Codex session and ask “Use BlinkDive to click Settings.” |

For an MCP request, bring the intended window forward, choose **Preview**, check the window and action, then choose **Confirm** or **Cancel**. The tool returns a status message. Register again if you move the executable. Run `codex mcp remove blinkdive` to remove the tool. **Disconnect** ends the model connection and revokes phone pairing.

Claude Desktop, Cursor and VS Code can launch `BlinkDive.exe --mcp` over stdio. Use an absolute executable path in the [client configuration](../README.md#other-mcp-clients). Check for the `desktop_action` tool and the `blinkdive://commands` resource.

## Compatible models

For Chat Completions, set the following environment variables before starting BlinkDive. Open **Settings… → Models**, select **Compatible API** and choose **Use compatible API**. For a model that selects one label at a time, enable **Limit API tasks to one button** before connecting.

| Variable | Value |
| --- | --- |
| `BLINKDIVE_CHAT_URL` | Full Chat Completions URL. Use HTTPS for remote servers. HTTP works on loopback. |
| `BLINKDIVE_MODEL` | The model ID served by the endpoint |
| `BLINKDIVE_API_KEY` | Optional bearer token supplied through the process environment |

**Where is the answer?** `Ask` displays a selectable, scrollable answer below the input without typing it into the target. Choose **Follow up** to start a new question; this only fills the prefix, and nothing is sent until you submit.

**What reaches the model?** `Ask` sends your question. `Follow up` includes the last exchange. Hiding the bar, opening Settings, changing the model or switching target windows clears that exchange. For `Task` commands, BlinkDive checks exact labels and common English requests first. For example, `Task Show my sent mail` can preview a unique **Sent Items** tab locally. If both **Sent** and **Sent Items** are visible, specify the exact label. A goal such as `Task Enable dark mode` may send the goal and up to 150 actionable control names, which can contain private text. Screenshots stay local. Settings shows request counts and the token usage your provider reports. [Model guide](../docs/Models.md)

With **Limit API tasks to one button** enabled, a recognized request stops if its matching control is missing. If the model suggests a label starting with **Send** or **Delete**, the request must explicitly name that action. You can always use the visible label, for example `Task Click Send`, and review the preview.

### TypeSafe Jev

Open **Settings… → Models** and select **TypeSafe Jev**. Disconnect the current provider first if one is active. Enter your TypeSafe API key and choose **Use TypeSafe Jev**. BlinkDive stores the entered key with Windows DPAPI for this user account and restores it the next time the app opens. If you set `TYPESAFE_API_KEY` before launching BlinkDive, leave the field empty to use it. Disconnect clears the saved key.

Jev selects one visible control for a `Task`. Local matching runs first. The request to TypeSafe uses `jev-1.14.0`, the goal and up to 150 control names. Check the highlighted control before confirming. Choose a chat model for questions and multi-step planning. [How Jev selection works](../docs/Models.md#typesafe-jev)

## Pair an iPhone

1. Connect the devices to the same private network. In BlinkDive **Settings… → Connections**, choose **Pair iPhone** and select your computer’s Wi-Fi address. Allow private network access if Windows asks.
2. Scan the code in BlinkDive on iPhone. Keep the code private. It grants access to desktop command requests and, while Codex is connected, questions.
3. Review incoming commands on the PC. Bring the intended window forward and reopen the bar if needed. Local commands work with Codex disconnected.

Pairing lasts up to 24 hours. Choose **Disconnect** next to iPhone, switch addresses or quit BlinkDive to revoke the code. Each session uses a fresh HTTPS certificate and token.

## Build and test

Install the [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0) on Windows. From the repository root in PowerShell, run the tests and publish a self-contained x64 executable. The HTTPS test uses a temporary listener on a private IPv4 interface.

```powershell
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
dotnet publish Windows/BlinkDive -c Release -r win-x64 --self-contained true `
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true `
  -p:EnableCompressionInSingleFile=true -o Windows/BlinkDive/bin/preview
.\Windows\BlinkDive\bin\preview\BlinkDive.exe
```

### Windows vs. macOS: one clickable test, no model

Open [the Windows parity fixture](../Benchmarks/WindowsParity.html) in a
desktop browser. In BlinkDive enter
`Local task Click Settings then click Dark then verify Dark mode enabled`.
Review and confirm once. The command works locally with no provider.
The fixture counts real page clicks and measures pointer arrival to mouse
down where it can observe both. That number is **not** microphone-to-action
or confirmation-to-result.

Open each case with a fresh page. Standard should click twice. In Slow, press
Esc after the first click; the counter must stay at one. Duplicate and
Premature result should stop after the first click without selecting Dark.
Hover changes target should stop without a click. Repeat at 100% and 150%
display scaling; include one monitor transition before approving. Do not
disable the click review or input validation to make a timing run faster.
