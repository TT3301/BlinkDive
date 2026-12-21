# InstaBox Development & Testing Handoff (Windows + RTX 5090 + macOS)

This document describes the standard workflow and security rules for testing BlinkDive across a Windows development machine and InstaBox cloud sandboxes (RTX 5090 Linux GPU and macOS).

## Roles of each environment

- **Local Windows**: Runs the `.NET 10` build, the 280 unit tests, the `publish-windows.ps1` single-file release with its 8-check `--smoke-test`, and real-world runs of `BlinkDive.exe`.
- **InstaBox RTX 5090 (Linux GPU, `--gpu rtx5090`)**: Hosts `scripts/gpu-server/server.py` (`Qwen3-VL-8B-Instruct-FP8` + `Qwen3-ASR-1.7B`) and serves vision and speech inference to local BlinkDive through an SSH tunnel bound only to `127.0.0.1`. See [INSTABOX_REMOTE_SETUP.md](INSTABOX_REMOTE_SETUP.md).
- **InstaBox macOS (`--template macos`, Pro plan or higher, 24-hour minimum lease)**: Builds the macOS `BlinkDive.app`, performs real-device verification, and records demos. **Never create a macOS machine automatically without the user's explicit consent.**

## Code and release status (`main`)

The `main` branch currently includes and has verified:

- **English-only visual grounding & loop protection**: All prompts in `GroundingSkill.cs` and `skills/blinkdive-grounding/SKILL.md` are English (locked by unit tests), with per-monitor DPI coordinate alignment, `[SELECTED]` state detection, and repeat-click / scroll-edge / no-change circuit breakers.
- **Unified model architecture**: `Settings → Models` is driven by a single active model, with built-in **ChatGPT OAuth**, **InstaBox GPU (5-gate encrypted pairing + hardware evaluation + model list and Add model)**, and **300+ models.dev providers**.
- **Voice**: **BlinkDive Live (offline Whisper + local ASR)**, **Codex Live (full-duplex ChatGPT Voice)**, **Gemini Live**, and hands-free continuous conversation.
- **Redesigned Settings**: Pure-black `#000000` dark mode with instant, stutter-free switching to light mode, fixed search placeholder on focus, smooth scroll damping, Christmas snowfall, and `--settings-audit` visual self-checks.
- **macOS & iOS**: Predictive on-device Earlybird-29M speech, Chinese commands, Keychain secret storage, Guide mode, and local routines.

## Windows quick verification & packaging

```powershell
# 1. Run all unit tests (280 + Replay tests)
dotnet test Windows/LiveReplay.Tests -c Release
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64

# 2. Publish the self-contained single file, then run the 8-check --smoke-test and black-box launch check in a clean environment
./scripts/publish-windows.ps1

# 3. Visually audit all 5 Settings tabs and dark / light switching
dist\windows-0.2.0\release\BlinkDive\BlinkDive.exe --settings-audit .\audit-out
```

## Common InstaBox CLI checks

```powershell
# Install and check sign-in (never write keys to files or Git)
npm install -g instabox
instabox whoami
instabox ls

# GPU health check (RTX 5090)
instabox exec <gpu-box> -- nvidia-smi
instabox exec <gpu-box> -- 'curl -sS http://127.0.0.1:8000/health'
```

## Security red lines

- Never write `INSTABOX_API_KEY` (`ibk_...`), `BLINKDIVE_API_KEY`, or personal machine credentials into the repository, logs, screenshots, or chat transcripts.
- Never expose the model server port to the public internet (always bind to `127.0.0.1` and use the SSH tunnel).
- Never create, delete, or stop existing InstaBox machines without the user's explicit confirmation.
- Keep all large caches and models under `/data`; don't fill the root filesystem `/`.
