# BlinkDive v0.2.2

Press **Space** once to pause desktop control and use your mouse and keyboard. Choose **Resume** to continue, or press **Esc** during control to stop. The first-run guide shows the shortcuts, permissions and privacy choices in English, Traditional Chinese or Simplified Chinese.

## Downloads

| Platform | Package | Installation |
| --- | --- | --- |
| Windows 10 version 2004 or later, Windows 11 · x64 | [BlinkDive-0.2.2-Windows-x64.zip](https://github.com/byte271/BlinkDive/releases/download/v0.2.2/BlinkDive-0.2.2-Windows-x64.zip) | Quit the previous tray app, extract the whole ZIP to a permanent folder and run `BlinkDive.exe`. The package includes .NET. [Windows guide](https://github.com/byte271/BlinkDive/blob/v0.2.2/Windows/README.md) |
| macOS 14 or later · Apple silicon | [BlinkDive-0.2.2-macOS-arm64.zip](https://github.com/byte271/BlinkDive/releases/download/v0.2.2/BlinkDive-0.2.2-macOS-arm64.zip) | Quit BlinkDive from the menu bar. Extract the ZIP, move `BlinkDive.app` to Applications and check Accessibility and Screen Recording permissions. [Getting started](https://github.com/byte271/BlinkDive/blob/v0.2.2/README.md#first-run) |
| iPhone · iOS 17 or later | Build from source with Xcode | Prebuilt `BlinkDive.ipa` and `BlinkDive-Runner.ipa` are not attached to this release (no full Xcode was available on the build host). Archive and sign both packages together with your Apple development certificate. [iPhone guide](https://github.com/byte271/BlinkDive/blob/v0.2.2/iOS/README.md) |

**Beta software.** BlinkDive can click, type and move the pointer. Try Guide mode first to see targets while keeping control. The Windows binary is unsigned. The macOS app is ad hoc signed and unnotarized.

Compare the SHA-256 digest of each download with its entry in [SHA256SUMS](https://github.com/byte271/BlinkDive/releases/download/v0.2.2/SHA256SUMS). In PowerShell use `Get-FileHash .\BlinkDive-0.2.2-Windows-x64.zip -Algorithm SHA256`. On Mac use `shasum -a 256 BlinkDive-0.2.2-macOS-arm64.zip`. Stop if the digest differs or the entry is missing.

## Desktop changes

- **First run.** The guide starts in English. See how to type or speak a request, watch the selected shortcut light up, and follow the bird to the menu bar or system tray. Change language in the upper right, check permissions, choose whether to reuse your local Codex login and set the shortcut that opens the bar. Closing the bar keeps BlinkDive in the Mac menu bar or Windows system tray. Use the bird icon to quit.
- **Privacy.** A detected Codex login stays unread until you allow local access. Skip it to keep using local commands. Codex Voice transcription is a separate choice. Change your decision in **Settings → Models**. [Model and privacy guide](https://github.com/byte271/BlinkDive/blob/v0.2.2/docs/Models.md#codex-credentials-and-privacy)
- **Control.** The screen edge glows blue during control and amber while paused. BlinkDive locks physical input during control and shows a rounded AI pointer. Mouse movement reveals the takeover hint. Choose Space, Pause (F15 on Mac), F8, F9 or F6 in Settings. Optional local observation can summarize window switches and filtered control labels for the next planning step after you resume.
- **Updates.** Desktop update checks use GitHub’s latest release. Drafts, prereleases and the legacy preview tags v0.4.1 and v0.4.2 are excluded. Installation requires a matching checksum and checks archive paths before extraction.
- **InstaBox.** Both desktop apps can use a different local tunnel port if the preferred port is busy. Choose **Connect** to reuse a running server. [InstaBox guide](https://github.com/byte271/BlinkDive/blob/v0.2.2/docs/INSTABOX_REMOTE_SETUP.md)

## Windows browser control

BlinkDive can target an open browser and filters out the system tray overflow window. For a continuous keyboard task, bring the standard light 4×4 board on [play2048.co](https://play2048.co/) to the front in Chrome with Laya connected. Say **“Play 2048 in Google Chrome using the arrow keys.”**

Laya confirms the goal. BlinkDive reads visible tiles and searches possible moves locally. It checks the outcome before sending another arrow and recognizes the winning tile even when the victory screen changes the layout. Keep the board centered and unobscured. A changed window, unreadable board or unsupported theme can stop play. [Instructions and limitations](https://github.com/byte271/BlinkDive/blob/v0.2.2/Windows/README.md#play-2048-with-laya)

## Windows voice, routing & stability fixes

- **Remote ASR & ChatGPT Voice.** Fixed Qwen3-ASR ISO language code normalization (`scripts/gpu-server/server.py`) with automatic client fallback & endpoint caching (`RemoteAsr`), added transient network retry for `RemoteAsr` and `LayaModel`, and fixed RFC-quoted multipart headers plus explicit consent/login notices and single-shot elapsed progress UI for ChatGPT Voice (`ChatGPTAccount`).
- **Speech recognition queuing & cancellation.** Added `AsrCoordinator` (1 active + max 1 latest pending segment, 30s remote circuit-breaker after 2 failures, instant cancellation on Stop/Esc, and safe handoff if `Submit()` races `CancelAll()`), unified `LocalWhisperAsr` locking with a fast local fallback tier and bounded `Shutdown()`, and guarded `LiveMicStream` startup disposal plus prevented double-microphone capture when `LiveMicStream` is already active.
- **Website vs. app vs. control routing & multi-turn context.** Added `TargetClassifier` (website-first resolution, browser/app suffix normalization preserving `谷歌浏览器` → Chrome, fuzzy Damerau-Levenshtein matching, card-level `SearchResultCard` grouping excluding left-rail navigation and `Sponsored` ads) and `SessionContext` (active site/app/search/topic tracking, pronoun & ordinal video resolution, descriptive video query matching, and spoken filler/noise filtering).
- **Laya loop prevention & localization.** Stopped `LayaModel` from offering `launch:` for the already-frontmost app or unrelated apps when visible controls exist, routed greetings cleanly without hitting the button picker, eliminated the `PendingQuestion` hijack trap on standalone commands, and aligned `LayaModel`, `VisionAgentLoop`, `DesktopAgent`, and `AgentOverlay` messages with `AppLanguage` (EN / 繁 / 简).
- **Instance launching & diagnostics.** Added `InstanceLauncher` version detection (`--replace-older`, stale Codex MCP inspection, non-blocking process command-line probe with timeout kill) and `[action]` / `[laya]` logging in `startup.log`.

## Verification summary

- Windows unit tests: `LiveReplay.Tests` **75/75** passed, `BlinkDive.Tests` **405/405** passed.
- Windows release bundle: `BlinkDive-0.2.2-Windows-x64.zip` (`87.57 MB`) passed all 10 `--smoke-test` checks on clean extracted output (note: separate staying-alive black-box launch check was skipped because an existing BlinkDive tray instance held the mutex during build).
- Remote GPU server: `python3 -m py_compile scripts/gpu-server/server.py` passed.
- macOS arm64 build (InstaBox `macOS 26.6.2`, Swift 6.4, SDK 26.5): `swift run -c release DiveReplay` passed (`p50 1.08 µs, p95 1.13 µs` cached exact lookup) and `./scripts/build.sh` built & strictly ad-hoc signed `BlinkDive.app` (Build 12). Note: `swift test` requires full Xcode (`XCTest.framework`), which is not installed on that Command Line Tools host; full Xcode tests run in GitHub Actions CI.

## iPhone

New installations default to English. Existing language selections are preserved. Update the app and its companion Runner together for cross-app tasks. [安装与验收](https://github.com/byte271/BlinkDive/blob/v0.2.2/iOS/VALIDATION.md)
