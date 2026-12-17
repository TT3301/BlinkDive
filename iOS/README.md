# BlinkDive for iPhone 0.4.0 (Beta)

[中文使用与验证说明](VALIDATION.md) · [UI smoke test](UITests/OceanFlow.swift) · [Control performance](../docs/iOS-Performance.md)

Open **BlinkDive.xcodeproj** in Xcode 26 or newer, select **BlinkDiveiOS** and run on an iPhone or simulator with iOS 17 or later. For a physical device, build the Rust library and sign the app, widget and UI test target as described below. Keep the full repository checkout. The iPhone app also compiles LiveGate.swift and SpeechPause.swift from the shared desktop source in ../Sources/DiveCore. The mobile core remains an independent Swift package.

## Live on iPhone

After the initial device check and Settings verification, use **Voice and device setup** to enable BlinkDive Live, continuous listening, spoken replies and hands-free navigation. Start once. Try “Open Settings”, “General”, “About”, then “Read my serial number”. The target stays in front between turns. Local serial values are spoken when enabled and omitted from history and Live Activity content. Be mindful of anyone within earshot.

Long-press the Dynamic Island for progress, finishing an utterance, interrupting a turn or stopping. iOS controls presentation. Supported built-in app launches and read-only Settings routes are recognized locally in English and Chinese. Direct launch is the default. “From Home open Settings” and “Spotlight Settings” request the icon and search routes. Other actions can still require review. Interruptions do not undo taps.

Each live order has a unique ID. The Runner can stay connected for the next utterance for up to 38 seconds between requests. This is independent of the microphone session. The test harness supplies deterministic transcripts and speech completion callbacks on Simulator, while navigation and reading still use Settings. Verify real microphone routes, pairing, the developer image, signing and Dynamic Island interactions on a physical iPhone.

## Try it

- Swipe through morning, golden hour, dusk and night. The waves and sky are rendered with Metal. Settings → Replay introduction opens it again. Reduce Motion and Low Power Mode pause the sea and disable the animated dock effect.
- The dock opens Talk, Browser, Skills, iPhone tasks and Computer. The droplet never delays switching tabs.
- In Talk, try “Add reminder Buy milk”. Check the title, then tap **Run approved steps**. When you authorize Reminders, BlinkDive saves a title in the default list and checks the result by identifier. Dates, alerts and recurring schedules are unsupported.

- Choose **Start a task** to check microphone access, speech downloads, Live Activities and your assistant. Grant access when prompted. You can also type “Find coffee in Maps”, “Search for live music tonight” or “Run shortcut Home”. Review the destination before opening it. Home should match the name of a shortcut on your phone.
- Hold a request in Talk and choose **Save as Skill**. Tap the bookmark to run it again or swipe to delete.
- In Browser, open a site and use its microphone or type “Scroll down”, “Go back” or “Read page”. Review the steps before tapping **Run**. “Tap Details, verify Specifications” resolves a unique button in the scanned controls locally and checks that the requested text newly appears in the same document on two successive reads. Navigation or missing evidence stops the check. Other requests use the selected assistant, which receives the page title, address and visible control descriptions. Browser actions are limited to the page inside BlinkDive.

## iPhone tasks and developer setup

The beta uses a second, development-signed app called BlinkDive Runner. Install both packages from the same build. Each manual order or live utterance receives its own checked XCUITest receipt over an authenticated local connection. No other automation server, computer bridge, or model subscription is needed for a literal path. Developer services and a local loopback provider are required. The voice, reminders, browser and desktop features work independently.

1. Use a supported iPhone running iOS 17 or later. Enable Developer Mode under Privacy & Security and confirm after restart. Connect to your Mac and let Xcode prepare the device in Devices and Simulators. Enable UI Automation in Settings → Developer. Device preparation may be needed again after a reboot.
2. Use one development signing team for both IPAs. Preserve the widget and the Runner’s nested BlinkDiveUITests.xctest bundle. Alternatively, from the repository root with Xcode 26, rustup and a developer account in Xcode, run `bash scripts/ios-install.sh TEAM_ID IPHONE_UDID` to build and install both with Xcode automatic signing. This can register identifiers and update your profiles. If IDs are unavailable, set unique bundle IDs for the three targets in Xcode. Keep the widget under the main app’s identifier. Keep the product names unchanged. To produce ad hoc IPAs for a signing tool use `bash scripts/ios-ipa.sh`.
3. Connect only your own unlocked iPhone by USB. On your Mac, run the supplied BlinkDive-Pair tool or `cargo run --release --locked --manifest-path iOS/DeviceSetup/Cargo.toml` from the root. Confirm the device before entering YES and approve Trust on the phone. AirDrop the new pairing file to your own phone and choose On My iPhone. The pairing file grants sensitive developer access. Never upload or share it.
4. Start LocalDevVPN for the local route to 10.7.0.1. Open **BlinkDive → iPhone tasks → Device setup** and import the pairing file. Delete the source copies after importing. Local storage uses AES-GCM with a device-only Keychain key while unlocked. Forget pairing deletes the local copy and key. It does not revoke trust on the iPhone.
5. **Check environment** tests the local connection, trust, Developer Mode, mounted image and presence of one Runner. **Open Settings and verify control** then has to navigate to General → About, read the iOS version and return to BlinkDive. Only this last step enables task execution. Do not launch the Runner manually.

Try “Check iOS version” or “Open Settings, tap General, tap About, verify Model Name”. In Talk prefix a custom request with “Phone task”. A literal plan supports one app, exact label taps, scrolling and named input, such as “type Search=weekend”. Include a final “verify” label. App names outside the built-in list require an exact bundle identifier. Apple Intelligence can draft other plans on supported devices. Review all steps and the expected label before running. A skill saves request text locally. Avoid saving personal data.

The Runner stops on alerts, conflicting controls or changes in the active app. It does not solve arbitrary interfaces or retry after partial execution. Matching a destination label does not establish that a transaction completed. Test only on your own device with non-sensitive tasks. This is experimental developer tooling, with no always-on background service. A locked phone or suspended process can break the session. Check the screen before trying again.

The device host and USB tool use [idevice](https://github.com/jkcoxson/idevice/tree/49e95846aede47a819177fcd51fcfbf92f1087a1) under its [MIT license](DeviceHost/idevice-LICENSE.txt). Both builds are locked. The first build requires network access.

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

Run `swift test` and `cargo test --locked --manifest-path DeviceHost/Cargo.toml` in this directory on macOS. The local bridge tests use Python 3 and OpenSSL. Run the scheme’s tests on a clean simulator for the Chinese introduction and both phone review paths. The simulator runs the Settings check with the same Runner code and a test channel. It does not exercise device pairing or provisioning. Screenshots are kept with the test result. Use a physical iPhone to check microphone input, camera scanning, Apple Intelligence and Live Activities.

[Ocean photograph](https://images.unsplash.com/photo-1518837695005-2083093ee35b) via [Unsplash](https://unsplash.com/license).
