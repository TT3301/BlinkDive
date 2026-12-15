# BlinkDive for iPhone (Beta)

Open **BlinkDive.xcodeproj** in Xcode 26 or newer, select **BlinkDiveiOS** and run on an iPhone or simulator with iOS 17 or later. For a physical device, select your signing team for the app and widget. This folder includes the Swift package, assets and widget.

## Try it

- Choose **Start a task** to check microphone access, speech downloads, Live Activities and your assistant. Grant access when prompted. You can also type “Find coffee in Maps”, “Search for live music tonight” or “Run shortcut Home”. Review the destination before opening it. Home should match the name of a shortcut on your phone.
- Hold a request in Talk and choose **Save as Skill**. Tap the bookmark to run it again or swipe to delete.
- In Browser, open a site and use its microphone or type “Scroll down”, “Go back” or “Read page”. Review the steps before tapping **Run**. Other requests use the selected assistant, which receives the page title, address and visible control descriptions. Browser actions are limited to the page inside BlinkDive.

## Voice and answers

Settings offers system, light and dark appearances. Language follows the system or uses English, Simplified Chinese or Traditional Chinese for the interface, speech and local or API replies.

Apple transcribes speech on the device. The first use may download a language model. Voice availability depends on your device and language. Tap the microphone to interrupt a reply or **Stop** to end the conversation.

Once Talk shows **Listening**, swipe Home to keep the voice session active. The microphone stays active until Stop, interruption, an error, review or the end of a single turn. During an answer, incoming audio is discarded. Use the Live Activity to stop the task or reopen BlinkDive for approval. Browser dictation and execution require the foreground. iOS controls background availability and access to other apps.

On supported iPhones with Apple Intelligence enabled, iOS 26 can answer questions locally. You can also choose an OpenAI-compatible HTTPS endpoint in Settings. Talk shows replies as they arrive from Apple Intelligence or a streaming Chat Completions endpoint. API keys are stored per HTTPS host and port in Keychain. Re-enter a key saved by an older build. Web search uses DuckDuckGo.

## Signing and renewal

**Settings → Signing & renewal** displays the embedded provisioning profile expiration when available. The Shortcuts action **Get BlinkDive Profile Expiration** returns that date. Check the installer for current validity, especially when a new profile was installed separately.

For an existing SideStore installation, sign in through SideStore and verify that it manages BlinkDive. Create a shortcut to connect its local VPN, wait for the connection and run the installer’s **Refresh All Apps** action. Run it manually, verify the result in SideStore and schedule it daily in Shortcuts. This refreshes all apps managed by SideStore. The app can launch the named shortcut. Signing and initial installer setup belong to the installer. Xcode installs require rebuilding in Xcode.

## Optional Windows connection

On the same Wi-Fi network, choose **Settings → Connections → Pair iPhone** in BlinkDive on Windows and select the Wi-Fi address. In the iPhone app, open Settings, choose **Pair Computer** and scan the code. Close Settings on Windows to review incoming desktop commands. The iPhone checks the connection again when you return to the app. Scan again after quitting the app or ending the computer session. A Windows session lasts up to 24 hours.

Windows still requires local review. With receipt support, the Computer tab checks the command status for about two minutes while iOS allows the app to run. Tap refresh next to a command to check again without sending it twice. Dismissing the Live Activity hides the status. Use Stop on Windows to cancel execution. With an older Windows build, check the result on the computer.

## Tests

Run `swift test` in this directory on macOS. The local bridge tests use Python 3 and OpenSSL. Use a physical iPhone to check microphone input, camera scanning, Apple Intelligence and Live Activities.

[Ocean photograph](https://images.unsplash.com/photo-1518837695005-2083093ee35b) via [Unsplash](https://unsplash.com/license).
