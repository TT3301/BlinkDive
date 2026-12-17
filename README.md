<p align="center">
  <img src="docs/media/icon.png" width="96" alt="">
</p>

<h1 align="center">BlinkDive</h1>

<p align="center">
  <strong>Control your desktop with a sentence.</strong><br>
  Speak or type in English. Review the highlighted target and confirm.
</p>

<p align="center">
  <a href="https://github.com/byte271/BlinkDive/releases/tag/v0.4.2"><strong>Download&nbsp;for&nbsp;Mac</strong></a> &ensp;
  <a href="Windows/README.md">Windows&nbsp;preview</a> &ensp;
  <a href="iOS/README.md">iPhone&nbsp;beta</a> &ensp;
  <a href="#build-from-source">Build</a> &thinsp;
  <a href="#commands">Commands</a> &thinsp;
  <a href="docs/benchmarks/">Benchmarks</a> &thinsp;
  <a href="docs/Models.md">Models</a>
</p>

<p align="center">
&thinsp; <a href="https://linux.do/"><img src="docs/media/linux-do.svg" align="absmiddle" width="90" height="32" alt="LINUX DO community"></a>
</p>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/preview.png">
  <img src="docs/media/BlueSquare.webp" alt="BlinkDive tracking a blue square in the macOS reaction test">
</picture>

<p align="center">
  <a href="https://raw.githubusercontent.com/byte271/BlinkDive/f3c109ffd321b3817442eb72957f4289b8d374df/docs/media/BlueSquare.webp">View animation</a> ·
  <a href="https://raw.githubusercontent.com/byte271/BlinkDive/main/docs/media/BlueSquare.mp4">Download MP4</a> ·
  <a href="#blue-square-demo">Try it</a>
</p>

**BlinkDive** runs in the macOS menu bar or the Windows system tray. It reads the front window and recognizes missing labels on device. Direct commands work offline. Connect a model for planning, questions and spoken replies.

The [iPhone beta](iOS/README.md) works on its own with voice, Maps, Shortcuts and a built-in browser. You can also pair it with a Windows PC.

On Windows 10 (2004+) and Windows 11 x64, the [Windows preview](Windows/README.md) uses your local Codex CLI login for optional model features. It also accepts questions and desktop requests from a paired iPhone. The instructions below cover macOS 14 and later.

## Get started

Download the [Apple silicon preview](https://github.com/byte271/BlinkDive/releases/tag/v0.4.2), unzip it and move BlinkDive to Applications. This preview is ad hoc signed and has no Apple notarization. If macOS blocks it, [build locally](#build-from-source).

1. Launch BlinkDive and bring a window with a **Settings** button to the front. The [Appearance example](Benchmarks/Appearance.html) works in a browser after you download the source.
2. Choose **Show BlinkDive** from the bird icon in the menu bar. Type `Find Settings` and press <kbd>Return</kbd>. The pointer marks the match for five seconds.
3. Try `Click Settings`. Review the highlighted button and press **Confirm**, or edit the command to change the target.

By default, BlinkDive asks before sending input. In **Settings…**, turn off **Confirm before running** to run direct commands on submission or final dictation. Model plans still need confirmation. Press **Esc** to stop.

When prompted, open **System Settings → Privacy & Security**. Accessibility lets BlinkDive inspect and operate controls. Screen Recording lets it recognize text and track the blue square in the target window. Reopen the app if macOS asks.

| Shortcut | Action |
| --- | --- |
| <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>Space</kbd> | Show or hide the bar |
| <kbd>⌘</kbd> <kbd>D</kbd> | Start dictation |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Confirm a preview |
| <kbd>Esc</kbd> | Stop |

## Blue square demo

From your local copy of the repository, open the [reaction test](Benchmarks/Reaction.html) in visual mode.

```sh
open "file://$PWD/Benchmarks/Reaction.html#visual"
```

Keep the grid visible. Add `?seed=1&seconds=20` before `#visual` for a reproducible short benchmark layout. Choose **Show BlinkDive** from the menu bar and type the command from the recording.

> Follow blue square for 20 seconds

Press <kbd>Return</kbd>, review the highlighted square and select **Confirm**. Each click moves the square. BlinkDive finds its new position and clicks again. Select **Stop** or press <kbd>Esc</kbd> to end tracking early. The page can download per-hit latency JSON for repeatable comparisons.

For a keyboard-focus regression check, open [Focus.html](Benchmarks/Focus.html), select **Start check**, then type only in BlinkDive. The page's key, edit, click and wheel counters should stay at zero while the command bar owns input.

## Commands

| Try saying or typing | What happens |
| --- | --- |
| `Find Export` | Highlight a unique match. |
| `Click the Save button on the right` | Pick the rightmost Save button when its position is unambiguous. |
| `Click Save, actually click Print` | Discard Save and preview Print. |
| `Focus the search field` | Select the search field or leave the cursor there if it already has focus. |
| `Type Draft 1` | Insert one line into a focused, non-secure text field. |
| `Type invoice in the search field` | Focus a validated editable field and type one non-private line into it; add `then press Return` to submit after review. |
| `Scroll down`, `Scroll down three times`, `Page down` | Preview a viewport-aware scroll at the pointer when it is inside the current window; say `Again` or `A little more` within fifteen seconds to repeat it. |
| `Press Return` / `Press Escape` | Send one whitelisted key after validation; key presses stay blocked in secure password fields. |
| `Back`, `Reload page`, `Open new tab`, `Next tab`, `Find`, `Zoom in` | Run browser navigation only when a known browser is active; reload always waits for review. |
| `Undo` / `Redo` | Send the standard undo or redo shortcut after validation. |
| `Press Command Space` / `Press Command Shift Z` | Send one whitelisted Command-key shortcut after validation. |
| `Launch Safari` / `Open the Notes app` | Open a matching installed app without typing a path. |
| `Open example.com` / `Go to https://example.com` | Open a validated HTTP or HTTPS address after review. |
| `Click` / `Double click` / `Right click` | Use the current pointer position inside the active window after local preview and confirmation. |
| `Click point 500 250 for Blue square` | Preview a coordinate-normalized visual click; double-click and right-click forms are also supported. |
| `Drag point 100 200 to 800 700 for File icon` | Preview a guarded visual drag inside the active window. |
| `Save routine Dark layout: Click Settings then click Dark then verify Dark mode enabled` | Save a per-app recipe without clicking anything. |
| `Run routine Dark layout` | Revalidate the saved steps in the same app, review them, then run and verify the visible result. |
| `Turn on notifications` | Check the current state and propose a click only if the checkbox is off. |
| `Follow Target for 10 seconds` | Click the control each time it settles at a new position. |

Use the full visible label for text recognized only by OCR, such as `Click Export`. For repeated labels, try `leftmost`, `rightmost`, `topmost` or `bottommost`. A role can also help distinguish a Search button from a Search field.

### Run a sequence

On Mac, to press buttons that are already visible, open Calculator, clear the display and submit one command.

> Press in order: 1, 2, 3, 4, Add, 5, 6, 7, 8, Equals

BlinkDive checks all 2–12 button names locally and shows the order for one confirmation. With **Confirm before running** off, a complete typed command runs immediately. The arrow follows each button. BlinkDive checks its name and position again before pressing it. Press **Esc** to stop. The example adds 1,234 and 5,678 to display 6,912.

### Wait for new controls between clicks

Open or reload the [Appearance example](Benchmarks/Appearance.html) in a browser and enter this command.

> Click Settings then click Dark then verify Dark mode enabled

Review the sequence and confirm once. BlinkDive clicks **Settings**, waits for **Dark** to appear, clicks it and checks for **Dark mode enabled**. The sample page switches to its dark theme and logs `2 received · Settings → Dark`.

- **Before the first click**, BlinkDive rechecks the window, target and position. Click previews expire after 12 seconds.
- **Between clicks**, the next label must appear in the same window and hold its position across two readings. An ambiguous, already visible or missing next step stops the sequence.
- **To take over**, press <kbd>Esc</kbd> or edit the remaining steps and confirm again. Switching or moving the window cancels pending work. Earlier clicks still count.

<details>
<summary><strong>Dictation and spoken corrections</strong></summary>

Use the microphone in the bar or press <kbd>⌘</kbd> <kbd>D</kbd>. On-device US English recognition requires Microphone and Speech Recognition permissions. Pause to finish or select the microphone again.

In **Settings → General → Live**, choose **BlinkDive Live** or **Gemini Live**. BlinkDive Live keeps audio on this Mac and can stop the next action while you speak. With confirmation off, a settled phrase can start before the recognizer closes. Delete and Send still wait for confirmation. Moving the pointer away stops the click. Gemini Live asks for an API key that stays in memory until you quit, then sends microphone audio to Google while dictation is open. Gemini's spoken output plays locally and desktop actions enter the same preview/validation gate as other commands. Screen context is off by default; enabling **Share screen context with Gemini** can send compressed window frames and concise visible text/control metadata to Google while listening.

Try saying `Click Save, actually… Print`. BlinkDive can highlight a unique Accessibility match while you speak. At “actually” or “I mean”, it clears the first preview. A correction received during confirmation cancels the pending click and requires a new confirmation. Words after `Type` are literal.

Say `Stop` during dictation. Press <kbd>Esc</kbd> or use **Stop** afterward. Choose **Speak Replies** in the menu bar to toggle spoken prompts and results. Speech input can interrupt playback when echo-cancelling voice processing is available.

</details>

<details>
<summary><strong>Tracking moving targets</strong></summary>

Follow runs for 1–60 seconds after confirmation. Named controls use Accessibility. Visual tracking supports a single solid blue, red or green square.

The compact bar shows the click count. Use the pencil to stop and edit, the microphone to start dictation or <kbd>Esc</kbd> to stop.

</details>

## Use Codex on Windows or macOS

Install [Codex CLI](https://developers.openai.com/codex/cli/) and open **Settings…** in BlinkDive.

- Under **Models**, choose **Codex → Connect Codex** to use your CLI login for questions, follow-ups and task planning. Sign in through Codex in your browser if prompted. Start with **Codex default** or select a listed model. Disconnect the current model first if needed.
- **Connections → Add to Codex** registers this copy of BlinkDive as a local MCP server. Start a new Codex session and ask “Use BlinkDive to click Settings.” Switch to the target window and choose **Preview**. Check the action, then choose **Confirm** within 12 seconds. Use **Cancel** or **Esc** to stop.

Codex can request clicks, click sequences, scrolling and short text entry through `desktop_action`. Each request requires local confirmation, even with **Confirm before running** off. The tool returns a status message. Check the window before retrying an interrupted sequence.

Run **Add to Codex** again after moving the app. To remove the tool, run `codex mcp remove blinkdive`. **Disconnect** ends the model connection independently.

### Other MCP clients

For Claude Desktop or Cursor, add this entry to the client’s `mcpServers` configuration. Use the absolute path to your installed copy. On Windows replace the command with a path such as `C:/Apps/BlinkDive/BlinkDive.exe`. In VS Code use the top-level key `servers` and set `"type": "stdio"` on the BlinkDive entry.

```json
{
  "mcpServers": {
    "blinkdive": {
      "command": "/Applications/BlinkDive.app/Contents/MacOS/BlinkDive",
      "args": ["--mcp"]
    }
  }
}
```

Restart the client and check for `desktop_action`. Clients with resource support can read `blinkdive://commands` for examples without opening a window or reading your screen. Allow up to 50 seconds for local review and execution.

## Connect a model

Choose **Settings… → Models** from the menu bar icon or press **⌘,** in the command bar and open **Models**. Select a provider, fill in the fields shown and choose **Apply**. Use **Test Model** to check the connection with three sample labels.

| Example | Sent to the configured provider |
| --- | --- |
| `Ask how do I export a PDF?` | The question only. Answers cannot run actions. |
| `Follow up, how do I do that in Pages?` | The question and one previous exchange. |
| `Task change the theme to dark` | An unresolved goal and window text labels. Screenshots stay on the Mac. |

Start a new question, hide the panel, change models or submit a desktop command to clear the previous exchange. Press <kbd>⌘</kbd> <kbd>D</kbd> to interrupt a spoken answer and start dictating.

BlinkDive supports Chat Completions, OpenAI Responses, Anthropic Messages, Gemini, Ollama and a custom JSON adapter. TypeSafe Jev can select one visible control for review. [Configure endpoints, automatic planning and custom runtimes →](docs/Models.md)

## Build from source

Use macOS 14 or later with Xcode 15 or later.

```sh
git clone https://github.com/byte271/BlinkDive.git
cd BlinkDive
./scripts/build.sh
open dist/BlinkDive.app
```

The build uses ad hoc signing by default. Set `SIGN_IDENTITY` to sign with a local identity. When upgrading, quit the previous app first. BlinkDive imports earlier model preferences once. Re-enter your API key after launch.

Run `swift test` for the core suite and `swift run -c release DiveReplay` for the portable replay. The [verification guide](docs/Verification.md) covers live window tests, corrections, tracking and timing traces.

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for the original MIT terms covering code from earlier previews.
