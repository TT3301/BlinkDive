# Set up BlinkDive with InstaBox

Windows and macOS can use the same Linux GPU server. For an NVIDIA L4, the desktop picker defaults to **Laya + ASR**. Laya chooses actions from visible control labels. Qwen3-ASR transcribes speech. Choose a Qwen3-VL preset if the task needs screenshots.

## Sign in on the desktop

1. Open **Settings → Models → InstaBox**. On Windows, select **Configure** to expand the panel.
2. Select **Install CLI** if needed. The installer needs Node.js and npm. You can also run `npm install -g instabox` in a terminal, then reopen BlinkDive.
3. Select **Sign in**. Follow the browser instructions and enter the device code if prompted. Windows opens a terminal for sign-in. macOS displays the prompt in Settings. Alternatively, enter your InstaBox API key in the secure field. The CLI is still needed for deployment and tunneling.
4. Select **Refresh**. Choose the Linux GPU machine by name. A macOS instance runs the desktop app and is excluded from the GPU list.

## Choose the right action

| Situation | Action | Result |
| --- | --- | --- |
| The server already runs BlinkDive | **Connect** | Opens the encrypted SSH tunnel, reads the loaded models and selects an available desktop model. Existing weights stay in place. |
| The GPU is paused or stopped | **Start**, then **Refresh** | Once the machine is running, try **Connect**. Starting a GPU can incur charges. |
| The machine has no server, or you want to change the loaded tier | Choose a preset, then **Deploy & connect** | Uploads the bundled server files, installs dependencies, loads the models and restarts the server. Other connected clients may lose their session. On Windows, disconnect first to reveal this action. |
| You need a new GPU | Enter a unique name, choose a GPU and preset, then **Create, deploy & connect** | Provisions a separate billable machine and installs the preset. **Create** alone only provisions the machine. |
| You want to prepare another model | **Install selected model** | Downloads weights on the connected GPU. Refresh to see the job state. Deploy the preset to load it. |
| Several desktop models are loaded | **Use** beside a loaded Laya or VLM entry | Changes the active planner. ASR and cached weights cannot be selected as planners. |

Keep the remote port at `8000` unless the server was deployed on another port. If that port is busy on your desktop, BlinkDive can use a free local port while keeping the remote port unchanged. Check the displayed mapping, for example `127.0.0.1:8001 → blinkdive-gpu:8000`. Leave unrelated local services running.

## Use Laya and GPU speech

Try **Click New Document** or **點擊儲存** when the named control is visible. Laya receives the goal, control labels and recent action context through `/v1/systemone`. It does not receive screenshots. A low-confidence choice prompts for clarification. Sensitive actions such as sending, deleting or paying still require review.

For remote dictation, choose **BlinkDive Live** in Voice settings. In the connected machine’s **Installed models** panel, enable **Use GPU speech recognition for BlinkDive Live** and start a new voice session. The switch appears only when ASR is loaded. Audio segments travel through the tunnel to `/v1/audio/transcriptions`. Disconnecting turns this option off.

**Test speed** measures server inference. Laya reports decisions per second and p50/p95 latency. These figures exclude microphone capture, transcription and desktop interaction.

**Disconnect** closes the tunnel. Reconnect after reopening BlinkDive. Check the machine’s status in InstaBox and stop it when finished if you no longer need it running. Disconnecting alone does not stop billing.

## Preset names

| Desktop picker | Installer argument | Use |
| --- | --- | --- |
| Laya + ASR | `laya` | Label-based decisions and GPU speech |
| Laya only | `laya-only` | Label-based decisions with separate dictation |
| Qwen3-VL 8B FP8 | `qwen3-vl-8b-fp8` | Visual tasks and speech |
| Qwen3-VL 4B | `qwen3-vl-4b` | Smaller vision model and speech |
| Qwen3-VL 32B AWQ | `qwen3-vl-32b-awq` | Larger vision model and speech, beyond a single L4’s memory budget |
| ASR only | `asr-only` | Speech without a desktop planner |

See [model sizes and GPU estimates](Model-Install-Pricing.md). The app and command-line installer have different defaults, so pass the tier explicitly when using the terminal.

## Optional terminal deployment

Use this method from the repository root instead of **Deploy & connect**. Replace `blinkdive-gpu` with the name of a running GPU machine. The commands work in PowerShell and macOS shells. If the CLI is signed out, run `instabox login` first. The trailing slash copies the contents of the server folder. The background job allows time for model downloads.

```sh
instabox whoami
instabox ls
instabox push blinkdive-gpu ./scripts/gpu-server/ /data/blinkdive-ai/src -p --all
instabox exec --background --json blinkdive-gpu '--' bash /data/blinkdive-ai/src/install-instabox.sh laya 8000
```

Replace `JOB_ID` below with the returned `jobId`. Wait for the job to finish before selecting **Connect** in BlinkDive.

```sh
instabox jobs wait blinkdive-gpu JOB_ID --timeout 30m
instabox exec blinkdive-gpu '--' curl -fsS http://127.0.0.1:8000/health
```

If the wait expires, check the existing job with `instabox jobs ls blinkdive-gpu` before retrying. Installer output can contain pairing information. Keep it private. The server reuses an existing bearer key on redeployment. Keep the service bound to loopback and keep the pairing file out of version control.

Windows also offers advanced manual pairing. If you choose that flow, follow the pairing command and fingerprint check shown in the app. The normal **Connect** flow retrieves the server key over the authenticated CLI.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Vision planner HTTP 503 on a Laya server | Reconnect using the latest desktop build. Check that Laya is loaded and active. A blank `vlm_model` is expected for Laya. Remove stale vision endpoint overrides from custom launch scripts. |
| No speech switch | Check `asr_model` in health. Deploy **Laya + ASR** instead of **Laya only** if you need remote dictation. |
| Downloaded model has no **Use** action | Check the status. Only a loaded desktop model can be selected. |
| Machine missing or tunnel unavailable | Check `instabox whoami`, `instabox ls`, the selected account and the port. Verify that the server is running before redeploying. |
| Sign-in is waiting | Check the code in Settings or the Windows terminal. You can also run `instabox login` locally, then refresh. |

The [iPhone client](../iOS/README.md) uses its own supported HTTPS endpoint. The desktop loopback address belongs to the desktop computer.
