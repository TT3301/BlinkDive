<p align="center">
  <img src="../docs/media/icon.png" width="88" alt="">
</p>

<h1 align="center">BlinkDive for iPhone</h1>

<p align="center">
  <strong>Your voice, your iPhone, under your control.</strong><br>
  On-device speech · reviewed automation · no model subscription required
</p>

<p align="center">
  <a href="#install">Install</a> &thinsp;·&thinsp;
  <a href="#what-it-does">Features</a> &thinsp;·&thinsp;
  <a href="#pairing-your-device">Pairing</a> &thinsp;·&thinsp;
  <a href="../docs/iOS-Performance.md">Performance</a>
</p>

> [!WARNING]
> **Beta software.** The automation Runner operates your own device through
> Apple's developer instrumentation. Pair only your own iPhone, review every
> step list before running it, and keep sensitive work out of scope. There is
> no always-on background service.

---

## What it does

| Surface | Capability |
| --- | --- |
| **Talk** | Continuous on-device voice in English and Chinese. English runs on a predictive streaming engine that recognizes each word as it ends. Spoken replies, interruption by speech, skills you can save and replay. |
| **Browser** | A built-in browser whose pages you control by voice — scroll, go back, read the page, tap reviewed controls. Actions stay inside BlinkDive. |
| **iPhone tasks** | Literal reviewed automation of your own device through a second, development-signed Runner: open apps, tap exact labels, scroll, type into named fields, verify the result. |
| **Computer** | Optional pairing with BlinkDive on Windows over Wi-Fi. Every desktop command is reviewed locally on the PC. |

Direct requests are answered on device. Apple Intelligence answers locally where available; an OpenAI-compatible endpoint is optional and uses per-host keys in Keychain.

## Install

BlinkDive for iPhone is distributed as source. You sign the two IPA packages
with **your own Apple development certificate** — the same flow as any
sideloaded app. Nothing is uploaded; the certificate never leaves your keychain.

```
Device          BlinkDive.ipa               the app you use
                BlinkDiveUITests-Runner.ipa the automation runner
```

### Requirements

- iPhone with **iOS 17 or later**, Developer Mode on (Privacy & Security → Developer Mode)
- A Mac with **Xcode 26** and a signing identity (a free Apple ID works; the profile expires weekly, a paid program yearly)
- [rustup](https://rustup.rs) for the device host library

### Build and sign

1. Clone the repository and open `iOS/BlinkDive.xcodeproj` in Xcode.
2. Select the **BlinkDiveiOS** scheme. In **Signing & Capabilities** pick your team for the app, the widget and the Runner target, keeping the product names unchanged. If the bundle identifiers are taken, set unique ones — keep the widget nested under the app's identifier.
3. Build the device host library once:

   ```sh
   cd iOS
   rustup target add aarch64-apple-ios
   cargo build --locked --manifest-path DeviceHost/Cargo.toml --target aarch64-apple-ios --release
   ```

4. Archive or build for your device, then install both `BlinkDive.app` and `BlinkDiveUITests-Runner.app` — Xcode's *Devices and Simulators* window, Apple Configurator, or your preferred signer all work. `bash scripts/ios-ipa.sh` produces unsigned IPAs if you sign with an external tool.
5. Prefer automation? `bash scripts/ios-install.sh` walks through team detection, device detection, signing and installation interactively.

> [!IMPORTANT]
> Both packages must carry the **same team** and be installed together. The
> Runner is useless — and inert — without the main app, and the main app
> refuses automation until the verification pass below succeeds.

## Pairing your device

The Runner drives your iPhone through developer services over a pairing file
that **grants sensitive control of the device**. Treat it like a password:
AirDrop it only to your own phone, never upload it, delete the copies after
import.

1. Connect the iPhone by USB, unlock it, approve **Trust**.
2. From the repository root, run the pairing tool:

   ```sh
   cargo run --release --locked --manifest-path iOS/DeviceSetup/Cargo.toml
   ```

   Confirm the device, type `YES`, and AirDrop the resulting pairing file to
   the phone. Choose **On My iPhone** when saving it.
3. Start a local tunnel (for example LocalDevVPN) so the phone can reach
   `10.7.0.1`.
4. In the app open **iPhone tasks → Device setup**, import the pairing file,
   then delete the source copies. Storage uses AES-GCM with a device-only
   Keychain key while unlocked.
5. Run **Check environment**, then **Open Settings and verify control**. The
   app navigates to General → About, reads the iOS version and returns. Only
   after this pass does automation unlock.

## Using it

- Say `Open Settings`, `General`, `About`, `Read my serial number`. Launches of built-in apps and read-only Settings routes are recognized locally in English and Chinese.
- Prefix a custom request with `Phone task`. A literal plan supports one app, exact label taps, scrolling, swipes, coordinate taps with evidence and named input — always with a final `verify` label. Review every step before running.
- The Runner stops on alerts, conflicting controls or a change of the front app. It does not retry partial executions or solve arbitrary interfaces.
- Long-press the Dynamic Island for progress or to stop. A locked phone or a suspended process ends the session.

## Voice and privacy

| What | Where it goes |
| --- | --- |
| Speech recognition | Apple on-device transcription |
| Voice replies | Synthesized on device |
| Serial numbers | Spoken locally, never written to history or Live Activities |
| Page titles and visible controls | Only to the assistant you explicitly selected |
| Pairing file | AES-GCM on your phone only |

## Renewal

Free provisioning profiles expire after seven days. **Settings → Signing &
renewal** shows the embedded profile's expiration; the Shortcuts action
**Get BlinkDive Profile Expiration** returns it for automations. SideStore
users can schedule its refresh shortcut daily. Xcode installs renew by
rebuilding.

## Tests

```sh
cd iOS && swift test
cargo test --locked --manifest-path DeviceHost/Cargo.toml
```

The simulator suite exercises the reviewed automation paths end to end with
the same Runner code. Microphone input, camera scanning, Apple Intelligence
and Live Activities need a physical iPhone. Measured control latencies and
their method are documented in [iOS performance](../docs/iOS-Performance.md).

---

<p align="center">
  <sub>Ocean photograph via <a href="https://unsplash.com/license">Unsplash</a> · Apache License 2.0</sub>
</p>
