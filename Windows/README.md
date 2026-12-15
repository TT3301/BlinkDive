# BlinkDive for Windows

The preview runs on Windows 10 version 2004 or later and Windows 11, x64. Open BlinkDive.exe as a regular user. The bird in the system tray opens the command bar and its context menu includes Quit.

Open **Settings…** from the tray or press **Ctrl+,** in the command bar. Choose the theme and tray icon, adjust animations, or turn off **Confirm before running**. The default is on. When off, direct commands run on submission or final dictation. Low-confidence transcripts, phone requests and `Task` plans still require review. Press **Esc** to stop.

## Try a command

Open the [Appearance example](../Benchmarks/Appearance.html) locally in a browser. With that window in front, press **Ctrl+Alt+Space**. If the shortcut is in use, try **Ctrl+Alt+B**. The steps below use the default confirmation setting.

1. Enter `Find Settings` and press **Enter**. A ring marks the button for five seconds.
2. Enter `Click Settings then click Dark then verify Dark mode enabled`. Check the highlighted target and the full sequence. Click **Confirm** or press **Ctrl+Enter** within 12 seconds.
3. BlinkDive checks the window again before clicking. It waits for Dark to appear and settle, then checks for the new success text. Press **Esc** to stop.

Editing invalidates a preview. If a step fails, check what the window already received before starting again. A sequence accepts up to six distinct labels in the same window.

| Command | Behavior |
| --- | --- |
| `Click Save, actually click Print` | Preview Print |
| `Turn on Notifications` | Check the current checkbox state |
| `Type hello` | Send up to 128 UTF-16 units to a focused, editable, non-password field |
| `Scroll down` | Scroll at the center of the window |
| `Follow blue square for 5 seconds` | Click one solid square as it moves and settles in the [reaction test](../Benchmarks/Reaction.html) |

Direct commands use Windows UI Automation and local OCR. Apps vary in how they expose controls. For dictation, install the English (US) speech pack, allow desktop microphone access and press **Ctrl+D**. A partial transcript can highlight a target while you speak.

## Connect Codex

Install [Codex CLI](https://developers.openai.com/codex/cli/) on PATH and restart BlinkDive. Open **Settings… → Connect Codex** and sign in through Codex in the browser if prompted. To let Codex request desktop actions, choose [**Add to Codex**](../README.md#use-codex-on-windows-or-macos). The integration targets CLI 0.177.4. Start with **Codex default**. The list comes from the installed CLI catalog and model access depends on your account.

- `Ask How do I switch themes?` sends the question. `Follow up Give me a shorter version` adds the last exchange. Hide the bar to clear that context.
- For `Task` commands, BlinkDive first checks for an exact local action. Other requests such as `Task Enable dark mode` send the goal and up to 150 actionable control names to the connected model. They can include private text. Screenshots stay local. BlinkDive previews the returned clicks and checks them locally.

Each request uses a temporary read-only CLI session. BlinkDive uses the existing CLI login and requires no separate API key. Select **Disconnect** to stop Codex requests and revoke phone pairing.

## Use a compatible model

Set `BLINKDIVE_CHAT_URL` to a Chat Completions endpoint and `BLINKDIVE_MODEL` to the model ID. Use HTTPS for remote endpoints. Local loopback servers can use HTTP. For a remote service that requires a bearer token, supply `BLINKDIVE_API_KEY` in the process environment. Restart BlinkDive and choose **Settings… → Compatible API → Use compatible API**. Select **Limit API tasks to one button** before connecting for models that only select a single label.

Settings shows requests and reported token usage for the current connection. Providers vary in which counts they report.

## Pair an iPhone

On the same private network, open the bird menu and choose **Pair iPhone**. Select the computer's Wi-Fi address, allow the app on the private network if Windows asks, then scan the code in BlinkDive on iPhone. Keep the code private. It grants access to Codex questions and lets the phone offer desktop commands.

Phone requests appear in the command bar for local preview and confirmation. Bring the intended window forward and reopen the bar with the shortcut if needed. Local desktop commands work even while Codex is disconnected.

Choose **Disconnect** next to iPhone, change the network address or quit BlinkDive to revoke the code. Pair again after 24 hours. Each session uses a fresh HTTPS certificate and token.

## Build and test

Run these commands from the repository root with the .NET 10 SDK on Windows. The HTTPS test starts a temporary listener on a private IPv4 interface.

```powershell
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
dotnet publish Windows/BlinkDive -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -o Windows/BlinkDive/bin/preview
```
