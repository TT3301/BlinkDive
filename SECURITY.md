# Security policy

BlinkDive can interact with the desktop and may connect to external AI providers. Reports about unintended actions, credential exposure, permission handling, data leakage, model or tool injection, and release integrity are especially valuable.

## Supported versions

Please test the latest stable [release](https://github.com/byte271/BlinkDive/releases/latest), or the current `main` branch if you are reporting a development-only issue. Older builds and previews may contain already-fixed issues. This project is in active development; we do not promise a fixed support lifetime or response SLA.

## Report a vulnerability privately

Use GitHub's [private vulnerability reporting](https://github.com/byte271/BlinkDive/security/advisories/new) if it is available for this repository. If it is not, open a public issue asking for a private reporting channel, without including the vulnerability details or attaching sensitive material.

Please include:

- The affected release, commit, platform and configuration.
- A clear description of the impact and required conditions.
- Minimal reproducible steps using a harmless local fixture or synthetic account.
- The expected and actual result, and any relevant redacted logs.
- Whether you found a possible mitigation.

Do not post API keys, session tokens, passwords, signing materials, private prompts, raw screenshots of personal information, or another person's data. Do not publicly disclose exploit details before maintainers have had a reasonable opportunity to investigate. We welcome responsible, coordinated disclosure and will acknowledge reporters who want public credit when appropriate.

## Safe testing

Only test systems and accounts you own or have explicit permission to test. Use isolated environments and benign inputs. Do not access other users' information, run destructive operations on real accounts, bypass OS security prompts, or try to evade third-party service limits.

If an automated action is not behaving as expected, stop it first. Review the selected window and permissions before resuming.

## Permissions and provider data

Review macOS Accessibility, Screen Recording, and microphone access when enabled. BlinkDive must respect the platform's permission boundary; a request to perform an action is not a request to bypass system consent.

When you connect a model, consult [docs/Models.md](docs/Models.md) to understand the selected provider, credential storage, and which information the provider may receive. A cloud model may receive the observations needed to fulfill your request. Do not use sensitive data in a bug report or benchmark.

If you suspect a credential was exposed, revoke or rotate it with the original provider, inspect recent usage, and report the issue privately.

## Release integrity

Download official builds from the [GitHub releases page](https://github.com/byte271/BlinkDive/releases). Compare published checksums where available. Review the release's signing and platform notes; a checksum confirms file integrity, not that an unsigned or unnotarized executable has been independently trusted by the OS.
