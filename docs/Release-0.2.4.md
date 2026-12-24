# BlinkDive v0.2.4

This beta focuses on reliable desktop actions, complete first-run configuration, and portable local experience.

- First-run setup now verifies required permissions, input and shortcut configuration. A model can be tested and saved or explicitly skipped. Keyboard-only mode is an explicit alternative when voice input is unavailable; it does not pretend microphone setup succeeded.
- Export and import private `.bdive` experience backups on the same operating system. Invalid, damaged or incompatible archives cannot replace the active experience. This remains advisory and is not a trained model.
- Reset BlinkDive in Settings to remove BlinkDive-owned preference and learned data, saved connections, and associated local data, then return to the setup guide. OS privacy grants, other apps, documents and cloud resources are not changed.
- Hardened slow scrolling and cancellation, text readback and repeat prevention, current-window checks, and multi-step completion verification. A visible change alone is not proof of a task's final state.
- Added contribution and security reporting guides.

## Downloads

- macOS arm64 (macOS 14+): ad hoc signed, not notarized. Quit the old app, extract and move BlinkDive.app to Applications; grant macOS permissions if prompted.
- Windows x64 (Windows 10 2004+ / Windows 11): unsigned self-contained desktop ZIP. Quit the old tray app and extract the complete folder before starting.
- iOS remains source-only; this desktop release does not claim full iOS validation.

Check the release asset SHA256SUMS before running the downloads. See [verification](Verification.md), [local experience](desktop-experience.md), [contributing](../CONTRIBUTING.md), and [security](../SECURITY.md).

## Verification before publication

- Windows: 202 portable tests, native settings audit, and eight controlled desktop checks (normal and multilingual slow scroll, intentional repeated input versus duplicate dispatch, Escape stopping after the first wheel event).
- macOS: native arm64 build and signature verification; standalone learning, archive migration, voice correction, display and multimodal request checks. An actual launch with unavailable mandatory OS permissions returned to onboarding and disabled Continue. The full XCTest suite is gated by native release CI; the rented local Mac has Command Line Tools but not XCTest.
- On both platforms a synthetic rule was verified in two layouts, exported, imported to a fresh profile and transferred to an unseen third layout; no-import and counterevidence controls were checked. Reset deletion scope is tested with disposable files rather than resetting a user's live credentials.

## Limits

Storage and UI action regression checks are not a live model or general computer-use benchmark. No new model is required or trained. Real-world success, latency, dual physical displays and microphone conditions vary. The public benchmark is a separate evaluation. Inkling-specific optimization is deferred.

Thanks to InstaBox and everyone testing BlinkDive.
