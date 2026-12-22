# Test BlinkDive with an InstaBox GPU

Follow the [desktop setup guide](INSTABOX_REMOTE_SETUP.md) for installation and the [verification checklist](Verification.md) for end-to-end tests.

- Windows runs the .NET 10 app, replay tests and packaging checks.
- An InstaBox Mac can build and launch the SwiftUI app. Full XCTest and iOS builds need Xcode.
- A Linux GPU hosts the model server. The desktop defaults are **NVIDIA L4** and **Laya + ASR**. Choose a Qwen3-VL tier for screenshot-based control.

## Test an existing deployment

1. Open **Settings → Models → InstaBox** and expand **Configure** on Windows. Sign in and refresh.
2. Use **Connect** on the running GPU. Check the loaded roles. A healthy Laya deployment can have an empty vision model field.
3. Run **Test speed**, then check a visible control in English and Chinese. Use synthetic labels or a test window. Distinguish server latency from end-to-end response time.
4. Test GPU speech with a short utterance. Disconnect and verify that the speech switch resets.

**Deploy & connect** restarts the service. Reserve it for installation or a planned tier change. **Create, deploy & connect** provisions a new billable instance.

## Windows quick verification & packaging

```powershell
# 1. Run all unit tests
dotnet test Windows/LiveReplay.Tests -c Release
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64

# 2. Publish the self-contained single file, then run the 8-check --smoke-test and black-box launch check in a clean environment
./scripts/publish-windows.ps1

# 3. Visually audit all 5 Settings tabs and dark / light switching
dist\windows-0.2.1\release\BlinkDive\BlinkDive.exe --settings-audit .\audit-out
```

## Common InstaBox CLI checks

```powershell
# Install and check sign-in (never write keys to files or Git)
npm install -g instabox
instabox whoami
instabox ls

# Replace blinkdive-gpu with your GPU name
instabox exec blinkdive-gpu '--' nvidia-smi
instabox exec blinkdive-gpu '--' 'curl -sS http://127.0.0.1:8000/health'
```

## Security red lines

- Never write `INSTABOX_API_KEY` (`ibk_...`), `BLINKDIVE_API_KEY`, or personal machine credentials into the repository, logs, screenshots, or chat transcripts.
- Never expose the model server port to the public internet (always bind to `127.0.0.1` and use the SSH tunnel).
- Never create, delete, or stop existing InstaBox machines without the user's explicit confirmation.
- Keep all large caches and models under `/data`; don't fill the root filesystem `/`.
