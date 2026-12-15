# BlinkDive for iPhone

Native SwiftUI iPhone companion app for **BlinkDive** with interruptible continuous voice conversation, Dynamic Island Live Activities, reviewable built-in browser control, App Intents (Siri, Shortcuts, Action Button), and Pairing Protocol v1 for connecting to a desktop BlinkDive instance over LAN.

## Features

- **Interruptible Continuous Voice (`Talk`)**: Hands-free voice loop powered by `AVAudioEngine`, `SFSpeechRecognizer`, and `AVSpeechSynthesizer`, reusing `DiveCore.SpeechTurn` for spoken corrections (`"actually..."`, `"stop"`). Tap the orb or Dynamic Island at any time to interrupt speech immediately (barge-in).
- **Dynamic Island & Lock Screen Live Activity**: Tracks listening, thinking, speaking, browser plan review, step progress, and desktop confirmation states with deep-link controls (`blinkdive://voice`, `blinkdive://stop`).
- **Two Connection Modes**:
  - **Paired PC (Pairing Protocol v1)**: Scan the desktop QR code over LAN. Uses strict private IPv4 validation, exact leaf TLS certificate DER SHA-256 pinning, no HTTP redirects, and in-memory-only Bearer token sessions (disconnecting requires re-scanning). The computer never sends API keys to the phone.
  - **Direct OpenAI-Compatible HTTPS API**: Supply your own HTTPS Chat Completions endpoint, model ID, and API key (stored only in iOS Keychain, with redirects disabled).
- **Reviewable Built-in Browser Control (`Browser`)**: Inspects visible interactive DOM elements inside `WKWebView` using an isolated `WKContentWorld.defaultClient`, never reads form values (`el.value` or editable text) as labels, and excludes sensitive editable inputs (passwords, one-time verification codes/OTPs, and payment/card fields) from both model prompts and execution. Plans 1–6 steps via `/v1/ask` (within the 2000 UTF-16 limit) or Direct API, draws a pre-confirmation highlight ring on the page, re-verifies the exact DOM node reference, document token, URL, sensitivity, read-only/enabled/visible state, link destination, and hit-test occlusion before and after `focus()`, and gates high-risk actions behind explicit extra approval.
- **Desktop Remote (`Desktop`)**: Sends commands up to 500 UTF-16 code units to `POST /v1/desktop` (preserving trailing spaces for `Type ...` / `please type ...` text commands). Commands are previewed on the computer and require local confirmation before executing. Local desktop commands continue to work even when `/v1/ask` returns HTTP 503 (e.g., Codex not connected).
- **App Intents**: Includes `Talk to BlinkDive`, `Ask BlinkDive`, and `Send Command to Computer` for Siri, Shortcuts, and the iPhone Action Button.

## iOS Screen Control & Cross-App Boundaries

BlinkDive for iPhone uses only public Apple frameworks (`SwiftUI`, `WebKit`, `AVFoundation`, `Speech`, `ActivityKit`, `WidgetKit`, `AppIntents`, `CryptoKit`, `Security`):

- **Supported**: Full inspect-highlight-confirm automation inside the built-in browser (`WKWebView`), system triggers via `AppIntents` / Siri / Shortcuts, and remote commands sent to a paired desktop.
- **Boundary**: iOS sandboxing does not expose public APIs to read or inject touches into unrelated third-party iOS apps. BlinkDive does not use private APIs, system permission bypasses, or account token extraction.

## Pairing Protocol v1

QR code JSON payload:

```json
{
  "v": 1,
  "host": "192.168.1.2",
  "port": 12345,
  "sha256": "<64 lowercase hex SHA-256 of leaf TLS cert DER>",
  "token": "<43-char unpadded base64url random token>"
}
```

- **Transport**: HTTPS only to RFC 1918 private IPv4 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), pinned to the exact leaf certificate DER SHA-256, with HTTP redirects disabled.
- **`POST /v1/ask`**: `Authorization: Bearer <token>`, body `{"question":"...","previous":{"question":"...","answer":"..."}}` (`previous` optional; `question` max 2000 UTF-16, `previous.answer` max 4000 UTF-16). Returns `200 {"answer":"..."}` or error `{"error":"..."}`.
- **`POST /v1/desktop`**: `Authorization: Bearer <token>`, body `{"command":"..."}` (max 500 UTF-16). Returns `200 {"answer":"..."}` and waits for local confirmation on the computer.

## Build & Test

Requirements: macOS with Xcode 16+ (tested with Xcode 26.6 / iOS 17+ deployment target).

### Run Core Unit & Local TLS Pinning Tests

```sh
swift test --package-path iOS
```

### Build & Run in Xcode / iOS Simulator

Open `iOS/BlinkDive.xcodeproj` in Xcode (or regenerate it from `iOS/project.yml` with `xcodegen generate`), select the `BlinkDiveiOS` scheme, and run on an iPhone simulator or physical iPhone:

```sh
xcodebuild \
  -project iOS/BlinkDive.xcodeproj \
  -scheme BlinkDiveiOS \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGN_IDENTITY="-" \
  build
```
