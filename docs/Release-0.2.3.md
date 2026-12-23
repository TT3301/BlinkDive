# BlinkDive v0.2.3

This beta focuses on more predictable desktop control, better local decisions, and learning from verified task outcomes.

## What changed

- Mandatory first-run setup on macOS and Windows, with a local-only option. Closing an unfinished setup does not skip it.
- More context-aware Open routing: websites, installed apps and visible controls are treated separately. Browser navigation follows the current browser rather than guessing that a website is an app.
- Improved Laya multi-step planning, local choice reasoning, exact final-state verification and loop prevention. Windows 2048 play uses local board reading and search with Laya for the goal/decision path; this is a specialized game workflow, not general-purpose reasoning evidence.
- Explicit multi-display targeting, including current-window display metadata, correct negative-coordinate handling, and rejection of display gaps or disconnected monitors.
- Speech target recovery proposes a unique close visible control after exact spoken matching fails, with review required. Sensitive or numeric alternatives are excluded; typed commands are unchanged.
- A dedicated desktop Qwen3-VL path sends the current window's image and control context, uses image-relative coordinates, and rechecks evidence before image-dependent input.
- Local task experience records verified visible outcomes separately from weak UI transitions and repeated no-change observations. After verified evidence in different layouts, it can prioritize a matching native candidate in another layout of the same app and goal. Counterevidence suppresses this prior. It never executes a saved coordinate or changes model weights. Disable or clear experience in Settings → Personalization & memory.
- Multi-correction speech chains preserve the latest read-only or question intent instead of promoting it to a click. MCP discovery is available before setup, but window metadata, control and session grants remain blocked until setup is complete.
- Reduced mechanical post-speech status messages and fixes across desktop onboarding, browser context, and action verification.

## Downloads

- [macOS arm64 ZIP](https://github.com/byte271/BlinkDive/releases/download/v0.2.3/BlinkDive-0.2.3-macOS-arm64.zip) — macOS 14+, Apple silicon. Quit the previous app, extract and move BlinkDive.app to Applications. Reauthorize Accessibility and Screen Recording when prompted. Ad hoc signed, not notarized.
- [Windows x64 ZIP](https://github.com/byte271/BlinkDive/releases/download/v0.2.3/BlinkDive-0.2.3-Windows-x64.zip) — Windows 10 version 2004+ / Windows 11. Quit the previous tray app, extract the whole ZIP and run BlinkDive.exe. Includes the .NET runtime; unsigned.
- iPhone: [build and sign from source](https://github.com/byte271/BlinkDive/blob/v0.2.3/iOS/README.md). No prebuilt IPA is provided in this desktop release. Device installation and full iOS validation are not claimed.

Verify both desktop archives against [SHA256SUMS](https://github.com/byte271/BlinkDive/releases/download/v0.2.3/SHA256SUMS). On Mac, use `shasum -a 256 BlinkDive-0.2.3-macOS-arm64.zip`. On Windows, use `Get-FileHash .\BlinkDive-0.2.3-Windows-x64.zip -Algorithm SHA256`. Stop if the digest differs.

## Verification and known limits

The pre-release candidate passed 169 portable Windows tests, with 170 passing after the correction-chain regression test was added; the WPF test project cross-compiled and the self-contained Windows executable published. macOS Build 20 passed standalone Swift checks for task experience, display geometry, voice correction and Qwen3-VL request construction, compiled, was ad hoc signed and launched. The release workflow additionally gates publication on native platform tests and the Windows package smoke check. See its associated Actions run for the actual results.

The 24 held-out synthetic UI layouts exercise candidate ranking with local experience; they are not a real model success-rate benchmark. Actual dual physical monitors, microphone misrecognition, live Qwen3-VL inference, real task learning gains, and end-to-end iOS operation still require separate testing. Speaking and acting concurrently is experimental; improvement of incremental execution and correction is deferred. For important tasks, finish the request before executing, use Guide mode, and press Escape if anything looks wrong.

See [desktop QA](https://github.com/byte271/BlinkDive/blob/v0.2.3/docs/DESKTOP-UPGRADE-QA.md), [experience design](https://github.com/byte271/BlinkDive/blob/v0.2.3/docs/desktop-experience.md), [verification](https://github.com/byte271/BlinkDive/blob/v0.2.3/docs/Verification.md), and [model setup](https://github.com/byte271/BlinkDive/blob/v0.2.3/docs/Models.md).

Thanks to [InstaBox](https://instabox.sh) for compute sponsorship and to everyone testing BlinkDive.
