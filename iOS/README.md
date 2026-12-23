<p align="center">
  <img src="../docs/media/icon.png" width="88" alt="">
</p>

<h1 align="center">BlinkDive for iPhone</h1>

<p align="center">
  <strong>Dual-mode voice &amp; remote desktop for iPhone — built with iOS 26/27 Liquid Glass.</strong><br>
  Standalone iPhone (Apple AI + InstaBox GPU) &nbsp;·&nbsp; Remote Windows PC (live screen, direct touch &amp; voice)
</p>

<p align="center">
  <a href="#install">Install</a> &thinsp;·&thinsp;
  <a href="#what-it-does">Features</a> &thinsp;·&thinsp;
  <a href="#pairing-your-device">Pairing</a> &thinsp;·&thinsp;
  <a href="../docs/iOS-Performance.md">Performance</a> &thinsp;·&thinsp;
  <a href="../README.md">macOS</a> &thinsp;·&thinsp;
  <a href="../Windows/README.md">Windows</a>
</p>

<p align="center">
  <a href="https://linux.do/"><img src="../docs/media/linux-do.svg" align="absmiddle" width="90" height="32" alt="LINUX DO community"></a>
</p>

<p align="center">
  <sub>Compute sponsored by</sub><br>
  <a href="https://instabox.sh"><img src="../docs/media/instabox.svg" align="absmiddle" width="96" height="32" alt="InstaBox — Compute Sponsor"></a>
</p>

> [!WARNING]
> **Beta software.** The automation Runner operates your own device through
> Apple's developer instrumentation. Pair only your own iPhone. The Runner displays the steps for a phone task before execution. There is
> no always-on background service.

---

## Dual-Mode Architecture (Switch Like Accounts)

Switch anytime in **Settings → Mode** (or from the top-left Liquid Glass mode pill):

| Mode | What it does |
| --- | --- |
| **Standalone iPhone** | **No computer required.** Luminous `BlinkDiveBloom` Liquid Glass voice home + Dynamic Island Live Activity. **BlinkDive Live** defaults to **on-device Apple AI** (Apple Intelligence + on-device Apple Speech), and lets you connect your own **InstaBox GPU** (`Qwen3-VL-8B-FP8` / `32B-AWQ` / `4B`) or any OpenAI-compatible HTTPS model with Keychain-stored keys. Includes voice Talk, built-in Browser control, Skills, and reviewed iPhone tasks. |
| **Remote Computer (Windows)** | **Live Windows screen & voice control over local Wi-Fi.** Pair **1 Windows PC at a time** via QR code (pinned TLS 1.3 SHA-256 fingerprint; re-pairing replaces the prior PC). View your live Windows desktop on iPhone (`POST /v1/screen`), tap / double-tap / right-click / scroll directly (`POST /v1/touch`), and tap the floating Liquid Glass mic orb to speak commands straight to Windows (`POST /v1/desktop`). |

## What it does

| Surface | Capability |
| --- | --- |
| **BlinkDive Live (Standalone)** | Centered `BlinkDiveBloom` Liquid Glass orb with continuous on-device Apple Speech AI in English and Chinese, Apple Intelligence local replies, optional InstaBox or custom HTTPS models, interruption by speech, and reusable Skills. |
| **Remote Windows PC** | Full-bleed live Windows desktop viewer with pinch-to-zoom, aspect Fit/Fill, live latency pill, direct touch ripple clicks (`click`, `doubleClick`, `rightClick`, `scroll`), and floating Speak-to-PC microphone over pinned LAN TLS. |
| **Browser** | A built-in browser whose pages you control by voice — scroll, go back, read the page, tap reviewed controls. Actions stay inside BlinkDive. |
| **iPhone tasks** | Literal reviewed automation of your own device through a second, development-signed Runner: open apps, tap exact labels, scroll, type into named fields, verify the result. |

The [InstaBox setup guide](../docs/INSTABOX_REMOTE_SETUP.md) covers desktop deployment. For standalone iPhone requests, use an OpenAI-compatible HTTPS endpoint reachable from the phone. The desktop loopback tunnel and Laya System One endpoint are for desktop use.

Direct requests are answered on device by default using **Apple Intelligence** and **on-device Apple Speech**; connecting an **InstaBox GPU** or custom OpenAI-compatible HTTPS endpoint is optional and uses per-host keys stored exclusively in iOS Keychain.

## Install

Fresh installs of v0.2.2 open in English. Existing language choices carry over. Build and sign from source with Xcode using the steps below (prebuilt `BlinkDive.ipa` and `BlinkDive-Runner.ipa` are not attached to the v0.2.2 release because the build host did not have full Xcode). When installing from any release that includes IPAs, download both packages together and verify each against `SHA256SUMS` before re-signing.

Re-sign the packages with **your own Apple development certificate** and the same team. Keep the widget and the Runner's embedded `BlinkDiveUITests.xctest` plug-in. If your signing tool strips either component, use Xcode. See the [Chinese installation and validation checklist](VALIDATION.md).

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

4. Build for your device, then install `BlinkDive.app` and `BlinkDiveUITests-Runner.app` with Xcode's *Devices and Simulators* window. To package both for external signing instead, run `bash scripts/ios-ipa.sh` from the repository root. The resulting IPAs require your development signature.
5. For interactive installation, run `bash scripts/ios-install.sh` from the repository root to select a team and device, sign and install.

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
- Prefix a custom request with `Phone task`. A literal plan supports one app, exact label taps, scrolling, swipes, coordinate taps with evidence and named input — always with a final `verify` label.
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

From the repository root on a Mac with Xcode and Rust installed, run the core tests, device host tests and simulator build.

```sh
cd iOS
swift test
cargo test --locked --manifest-path DeviceHost/Cargo.toml
xcodebuild -project BlinkDive.xcodeproj -scheme BlinkDiveiOS -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The simulator suite exercises the reviewed automation paths end to end with
the same Runner code. Microphone input, camera scanning, Apple Intelligence
and Live Activities need a physical iPhone. Measured control latencies and
their method are documented in [iOS performance](../docs/iOS-Performance.md).

---

<p align="center">
  <sub>Ocean photograph via <a href="https://unsplash.com/license">Unsplash</a> · Apache License 2.0</sub>
</p>
