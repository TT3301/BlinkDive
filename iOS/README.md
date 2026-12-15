# BlinkDive for iPhone

Open **BlinkDive.xcodeproj** in Xcode 26 or newer, select **BlinkDiveiOS** and run on an iPhone or simulator with iOS 17 or later. For a physical device, select your signing team for the app and widget. This folder includes the Swift package, assets and widget.

## Try it

- Tap the microphone or type “Find coffee in Maps”, “Search for live music tonight” or “Run shortcut Home”. Review the destination before opening it. Home should match the name of a shortcut on your phone.
- Hold a request in Talk and choose **Save as Skill**. Tap the bookmark to run it again or swipe to delete.
- In Browser, open a site and try “Scroll down”, “Go back” or “Read page”. Review the steps before tapping **Run**. Other requests use the selected assistant, which receives the page title, address and visible control descriptions. Browser actions are limited to the page inside BlinkDive.

## Voice and answers

Apple transcribes speech on the device. The first use may download a language model. Voice availability depends on your device and language. Tap the microphone to interrupt a reply or **Stop** to end the conversation.

On supported iPhones with Apple Intelligence enabled, iOS 26 can answer questions locally. You can also choose an OpenAI-compatible HTTPS endpoint in Settings. Talk shows replies as they arrive from Apple Intelligence or a streaming Chat Completions endpoint. The API key stays in Keychain. Web search uses DuckDuckGo.

## Optional Windows connection

On the same Wi-Fi network, choose **Settings → Connections → Pair iPhone** in BlinkDive on Windows and select the Wi-Fi address. In the iPhone app, open Settings, choose **Pair Computer** and scan the code. Close Settings on Windows to review incoming desktop commands. The iPhone checks the connection again when you return to the app. Scan again after quitting the app or ending the computer session. A Windows session lasts up to 24 hours.

## Tests

Run `swift test` in this directory on macOS. The local bridge tests use Python 3 and OpenSSL. Use a physical iPhone to check microphone input, camera scanning, Apple Intelligence and Live Activities.

[Ocean photograph](https://images.unsplash.com/photo-1518837695005-2083093ee35b) via [Unsplash](https://unsplash.com/license).
