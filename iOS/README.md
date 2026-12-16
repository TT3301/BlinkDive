# BlinkDive for iPhone 0.2.0 (Beta)

[中文使用与验证说明](VALIDATION.md) · [UI smoke test](UITests/OceanFlow.swift)

Open **BlinkDive.xcodeproj** in Xcode 26 or newer, select **BlinkDiveiOS** and run on an iPhone or simulator with iOS 17 or later. For a physical device, select your signing team for the app and widget. Keep the full repository checkout. The iPhone app also compiles LiveGate.swift and SpeechPause.swift from the shared desktop source in ../Sources/DiveCore. The mobile core remains an independent Swift package.

## Try it

- Swipe through morning, golden hour, dusk and night. The waves and sky are rendered with Metal. Settings → Replay introduction opens it again. Reduce Motion and Low Power Mode pause the sea and disable the animated dock effect.
- The dock opens Talk, Browser, Skills, iPhone tasks and Computer. The droplet never delays switching tabs.
- In Talk, try “Add reminder Buy milk”. Check the title, then tap **Run approved steps**. When you authorize Reminders, BlinkDive saves a title in the default list and checks the result by identifier. Dates, alerts and recurring schedules are unsupported.

- Choose **Start a task** to check microphone access, speech downloads, Live Activities and your assistant. Grant access when prompted. You can also type “Find coffee in Maps”, “Search for live music tonight” or “Run shortcut Home”. Review the destination before opening it. Home should match the name of a shortcut on your phone.
- Hold a request in Talk and choose **Save as Skill**. Tap the bookmark to run it again or swipe to delete.
- In Browser, open a site and use its microphone or type “Scroll down”, “Go back” or “Read page”. Review the steps before tapping **Run**. “Tap Details, verify Specifications” resolves a unique button in the scanned controls locally and checks that the requested text newly appears in the same document on two successive reads. Navigation or missing evidence stops the check. Other requests use the selected assistant, which receives the page title, address and visible control descriptions. Browser actions are limited to the page inside BlinkDive.

## iPhone tasks (experimental)

Try “Check iOS version” or “Open Settings, tap General, tap About, verify Model Name”. Use exact labels from your device. In Talk, start custom requests with “Phone task”. The on-device Apple model can prepare other requests on supported devices. The review screen shows every step and the final check. Saving a skill stores request text locally, so avoid saving private data. Each run requires a new review.

These paths need the separate [Poki app](https://github.com/JosssphZhou/poki) on this iPhone with its runner and local listener active. Select **Check Poki connection**. Approve only **BlinkDive on this iPhone** in Poki. Keep the owner's action approvals enabled. If iOS suspends either process, return and check again. Poki calls this a computer connection over USB because its v1 listener classifies non-Wi-Fi paths this way. BlinkDive uses loopback only. The first accepted peer key is pinned. Forgetting it here does not revoke permissions in Poki.

BlinkDive submits one reviewed path, requests text without pictures, and checks the final control. At most one extra read is made. A confirmed path requests a return to the originating app. An interrupted request can have partial effects. Check the screen before retrying. **Stop** closes the connection and cannot undo actions already sent. A receipt from Talk stays local to that conversation and does not become model context.

The same-device path is experimental and needs physical-device validation. This build does not embed Poki, provide universal control on stock iOS or perform autonomous recovery in other apps. Native reminders, browser controls, Maps, Shortcuts and optional Windows pairing work independently.

## Voice and answers

Settings offers system, light and dark appearances. Interface language follows the system or uses English, Simplified Chinese or Traditional Chinese. Choose a voice locale separately in Settings or Start a task. It controls recognition, synthesized speech and the language instruction for local and API answers. Paired computers retain their own response settings.

Apple transcribes speech on the device. The first use may download a language model. Voice availability depends on your device and language. Tap the microphone to interrupt a reply or **Stop** to end the conversation.

Once Talk shows **Listening**, swipe Home to keep the voice session active. The microphone stays active until Stop, interruption, an error, review or the end of a single turn. With BlinkDive Live enabled on echo-processed audio routes, sustained speech after a quiet period can interrupt thinking or playback. A short rolling buffer in memory preserves the start of the next utterance. On other routes, tap the microphone to interrupt. For a noisy room, tap the microphone to finish dictation manually. Use the Live Activity to stop the task or reopen BlinkDive for approval. Browser dictation and execution require the foreground. iOS controls background availability and access to other apps.

On supported iPhones with Apple Intelligence enabled, iOS 26 can answer questions locally. You can also choose an OpenAI-compatible HTTPS endpoint in Settings. Talk shows replies as they arrive from Apple Intelligence or a streaming Chat Completions endpoint. API keys are stored per HTTPS host and port in Keychain. Re-enter a key saved by an older build. Web search uses DuckDuckGo.

## Signing and renewal

**Settings → Signing & renewal** displays the embedded provisioning profile expiration when available. The Shortcuts action **Get BlinkDive Profile Expiration** returns that date. Check the installer for current validity, especially when a new profile was installed separately.

For an existing SideStore installation, sign in through SideStore and verify that it manages BlinkDive. Create a shortcut to connect its local VPN, wait for the connection and run the installer’s **Refresh All Apps** action. Run it manually, verify the result in SideStore and schedule it daily in Shortcuts. This refreshes all apps managed by SideStore. The app can launch the named shortcut. Signing and initial installer setup belong to the installer. Xcode installs require rebuilding in Xcode.

## Optional Windows connection

On the same Wi-Fi network, choose **Settings → Connections → Pair iPhone** in BlinkDive on Windows and select the Wi-Fi address. In the iPhone app, open Settings, choose **Pair Computer** and scan the code. Close Settings on Windows to review incoming desktop commands. The iPhone checks the connection again when you return to the app. Scan again after quitting the app or ending the computer session. A Windows session lasts up to 24 hours.

Windows still requires local review. With receipt support, the Computer tab checks the command status for about two minutes while iOS allows the app to run. Tap refresh next to a command to check again without sending it twice. Dismissing the Live Activity hides the status. Use Stop on Windows to cancel execution. With an older Windows build, check the result on the computer.

## Tests

Run `swift test` in this directory on macOS. The local bridge tests use Python 3 and OpenSSL. Run the scheme’s tests on a clean simulator for the Chinese introduction and both phone review paths. The UI test cancels before execution. Screenshots are kept with the test result. Use a physical iPhone to check microphone input, camera scanning, Apple Intelligence and Live Activities.

[Ocean photograph](https://images.unsplash.com/photo-1518837695005-2083093ee35b) via [Unsplash](https://unsplash.com/license).
