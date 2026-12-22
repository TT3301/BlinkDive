# Installable model prices

BlinkDive only installs the presets in the GPU catalog. Weights for these presets are free to download. The paid part is the InstaBox machine that runs them.

Prices below are InstaBox on-demand rates published on 21 December 2026. Runtime is billed by the second while the machine is running. CPU and memory are included in the all-in GPU figures on the [InstaBox pricing page](https://instabox.sh/docs/account/pricing).

| GPU | GPU-hour | All-in hour | VRAM | Best for |
| --- | ---: | ---: | ---: | --- |
| Tesla T4 | $0.49 | $0.572 | 16 GB | Laya, ASR |
| RTX 4090 | $0.59 | $0.692 | 24 GB | Qwen3-VL 4B, Qwen3-VL 8B FP8 |
| RTX 5090 | $0.99 | $1.10 | 32 GB | Qwen3-VL 32B AWQ, fastest Qwen steps |
| L4 | $0.64 | $0.765 | 24 GB | Desktop default for Laya + ASR |

See [desktop installation](INSTABOX_REMOTE_SETUP.md) for the six presets. The table below lists example hardware rather than picker defaults. Downloading weights uses storage. Disconnecting the desktop tunnel leaves the machine running.

## Example configurations by preset

| Preset | What it runs | Download | Fit | Cheapest comfortable GPU | All-in cost |
| --- | --- | ---: | --- | --- | ---: |
| `laya-only` | Laya decision model | ~2 GB | 2 GB VRAM | T4 | $0.572/hr |
| `laya` | Laya + Qwen3-ASR-1.7B | ~5 GB | 6 GB VRAM | T4 | $0.572/hr |
| `asr-only` | Qwen3-ASR-1.7B | ~3.5 GB | 4 GB VRAM | T4 | $0.572/hr |
| `qwen3-vl-4b` | Qwen3-VL 4B + ASR | ~10 GB | 9 GB VRAM | RTX 4090 | $0.692/hr |
| `qwen3-vl-8b-fp8` | Qwen3-VL 8B FP8 + ASR | ~12 GB | 14 GB VRAM | RTX 4090 | $0.692/hr |
| `qwen3-vl-32b-awq` | Qwen3-VL 32B AWQ + ASR | ~22 GB | 26 GB VRAM | RTX 5090 | $1.10/hr |

Laya is the cheapest fast path for choosing a visible control: one forward pass, no generated tokens. Qwen3-VL 8B FP8 on an RTX 4090 is the best price for screenshot-heavy multi-step work. Use the RTX 5090 when the 32B model is required or when 4090 capacity is unavailable.

Hosted TypeSafe Jev is a separate API, not an installable GPU preset. Its published rate is $0.042 per million input tokens.

## Measure the machine you actually got

After the encrypted tunnel is connected, use **Settings → Models → InstaBox → Test speed**. The server runs a short local benchmark and returns p50/p95 latency plus decisions per second for Laya or tokens per second for Qwen.
