# Contributing to BlinkDive

Thanks for helping make BlinkDive a reliable, native desktop assistant. Small, well-tested fixes are just as valuable as new features.

## Before you start

- Search [issues](https://github.com/byte271/BlinkDive/issues) and [pull requests](https://github.com/byte271/BlinkDive/pulls) for an existing discussion.
- For a substantial change to the agent, permissions, model integration, or user interface, open an issue first so we can agree on the approach.
- Use the latest stable release when reporting a bug. Include your OS version, BlinkDive version, the model or local mode you used, and steps that reproduce the problem.
- Report vulnerabilities privately using [SECURITY.md](SECURITY.md), not a public issue.

## Set up a development environment

Fork the repository and create a branch from `main`.

```sh
git clone https://github.com/<your-account>/BlinkDive.git
cd BlinkDive
git switch -c fix/short-description
```

### macOS

macOS 14 or later is required. Install the Swift/Xcode command-line tools.

```sh
swift test
./scripts/build.sh
swift run -c release DiveReplay
open dist/BlinkDive.app
```

The optional `./scripts/sign-cert.sh` creates a local development signing certificate. Grant Accessibility and Screen Recording through macOS normally; never modify the system permission database or disable security protections to make a test pass.

### Windows

Use Windows with the .NET 10 SDK and PowerShell.

```powershell
dotnet test Windows/LiveReplay.Tests -c Release
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
./scripts/publish-windows.ps1
```

### iPhone

See [iOS/README.md](iOS/README.md) for Xcode setup and [iOS/VALIDATION.md](iOS/VALIDATION.md) for physical-device checks. Keep simulator and device results separate.

## Make a change

- Keep each pull request focused. Prefer native interfaces and existing components over new dependencies unless there is a clear reason.
- Keep user-visible text and localization consistent with the app. For UI changes, include a short screenshot or recording with synthetic data.
- Do not add hard-coded benchmark answers, fixture-specific production rules, or model-specific assumptions without a generalizable reason and tests.
- Preserve the user's control: explicit stop, cancellation, safe target selection, ambiguity handling, and permissions must continue to work.
- Do not commit API keys, OAuth tokens, signing certificates, machine-specific configuration, recordings of private data, or generated build artifacts.
- Update applicable documentation and tests when behavior changes.

## Test what changed

Run the tests for your platform before opening a PR. For desktop actions, verify the result in the target app rather than relying on the assistant's success message. Use a disposable profile and synthetic data; [docs/Verification.md](docs/Verification.md) includes reproducible scenarios.

For changes to automation or models, report the exact commit/build, OS, model and relevant settings, test inputs, observed final state, and known limitations. For performance claims, report the measurement boundaries and raw counts. Do not combine simulation, real UI, and different hardware results as if they were the same test.

## Open a pull request

Include:

1. The problem and why the change fixes it.
2. What changed and any compatibility or security implications.
3. The commands and real-world checks you ran, with actual results.
4. Any remaining limitations or untested platforms.

Keep commits descriptive. Avoid unrelated formatting changes. CI passing is necessary, but it is not a substitute for a real UI check where the change affects real UI behavior.

By submitting a contribution, you agree that your contribution is licensed under the project's [Apache License 2.0](LICENSE). Keep attribution and notices for any third-party material.
