# BlinkDive on an InstaBox GPU

## Connect from Windows or macOS

1. Open **Settings → Models → InstaBox**. On Windows, expand **Configure**. Install the InstaBox CLI if needed, sign in, then choose **Refresh**.
2. If your GPU already runs BlinkDive, click **Connect** beside the running machine. This opens the local tunnel and reads the server’s loaded models. Reconnect after restarting BlinkDive.
3. For a new installation, select the model tier and choose **Deploy & connect** on the intended GPU. Deployment restarts the model server on that machine. **Create, deploy & connect** provisions a separate machine and can incur charges.
4. **Install selected model** downloads weights to the connected GPU. Use **Refresh** to check progress. To load downloaded weights, select the tier and deploy it. On Windows, disconnect first to reveal **Deploy & connect**. **Use** is available only on loaded desktop models.
5. **Disconnect** closes the tunnel. Stop the cloud machine separately when you are finished to avoid leaving a GPU running.

### Laya and speech on an L4

**Laya + ASR** runs **convaiinnovations/laya** for choices and **Qwen3-ASR-1.7B** for speech. **Laya only** omits speech. Laya receives the goal, labels and action context through **/v1/systemone**. It receives no screenshots. Use an exact label for direct control, such as “click Save” or “點擊儲存”. An uncertain choice prompts for clarification. For image interpretation, deploy a vision model.

On Windows or macOS, enable **Use GPU speech recognition for BlinkDive Live** in the connected model list. This sends voice segments through the tunnel until you disconnect. Local voice options remain available.

If a previous version showed **Vision planner failed (HTTP 503)** on a Laya machine, reconnect to refresh the model list. Verify that Laya is loaded and active. A server running Laya without a VLM cannot answer **/v1/chat/completions** requests.

## Manual installation and Windows pairing

The server listens on loopback. The app forwards the port through SSH and stores the server key locally using Windows DPAPI or macOS Keychain. The following instructions cover the manual setup and the advanced Windows pairing flow.

## Step 0: Sign in to your InstaBox account (required)

Before creating any tunnel or pairing, BlinkDive confirms that you are signed in to your own InstaBox account:

1. If the `instabox` CLI is not installed locally:
   ```bash
   npm install -g instabox
   ```
2. Sign in with a device code (or click **Settings → Models → InstaBox GPU → Sign in** in BlinkDive):
   ```bash
   instabox login
   ```
   - The terminal opens a browser page and shows a one-time device code. Complete authorization with **GitHub** or **Google**.
3. Confirm the account is ready:
   ```bash
   instabox whoami
   ```
   > Alternative: create an API key (`ibk_...`) in the InstaBox Dashboard, expand **Advanced options**, and paste it into the **InstaBox API key** field (stored only with Windows DPAPI encryption).

---

## Step 1: Run the one-line installer on the InstaBox

Run it from your machine with `instabox exec` (or SSH into the GPU machine and run it directly):

```bash
instabox exec <your-sandbox-name> -- 'mkdir -p /data/blinkdive-ai && curl -fsSL https://raw.githubusercontent.com/byte271/BlinkDive/main/scripts/gpu-server/install-instabox.sh -o /data/blinkdive-ai/install-instabox.sh && bash /data/blinkdive-ai/install-instabox.sh qwen3-vl-8b-fp8 8000'
```

> To install a locally modified version that has not been pushed yet, push the scripts directly. **Keep all models and environments under `/data` so they don't fill the 19 GB root filesystem `/`.**
>
> ```bash
> instabox push <your-sandbox-name> ./scripts/gpu-server /data/blinkdive-ai/src
> instabox exec <your-sandbox-name> -- 'bash /data/blinkdive-ai/src/install-instabox.sh qwen3-vl-8b-fp8 8000'
> ```

---

## Step 2: Model presets, VRAM, and speed estimates

Replace `qwen3-vl-8b-fp8` in the command above with any preset below (speeds are estimates for a single RTX 5090). BlinkDive installs only these catalog presets. Price notes are in [Model install pricing](Model-Install-Pricing.md).

| Preset | Vision model (VLM) | Speech model (ASR) | Est. VRAM | Download | Est. speed (5090) | Best for |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `laya` | Laya decision model | `Qwen/Qwen3-ASR-1.7B` | **~6 GB** | ~5 GB | ~20–60 ms/decision | Fastest control choice; one forward pass, no generated tokens |
| `laya-only` | Laya decision model | *(disabled)* | **~2 GB** | ~2 GB | ~20–45 ms/decision | Cheapest decision-only install |
| `qwen3-vl-8b-fp8` *(recommended for vision)* | `Qwen/Qwen3-VL-8B-Instruct-FP8` | `Qwen/Qwen3-ASR-1.7B` | **~14 GB** | ~12 GB | ~120–320 ms/step | Best balance of accuracy and speed; reliably recognizes color swatches, selection state, and buttons |
| `qwen3-vl-4b` | `Qwen/Qwen3-VL-4B-Instruct` | `Qwen/Qwen3-ASR-1.7B` | **~8–10 GB** | ~10 GB | ~80–200 ms/step | Fastest responses; suits lower-VRAM GPUs or rapid back-to-back actions |
| `qwen3-vl-32b-awq` | `Qwen/Qwen3-VL-32B-Instruct-AWQ` | `Qwen/Qwen3-ASR-1.7B` | **~24–27 GB** | ~22 GB | ~380–820 ms/step | Strongest understanding; suits complex multi-step web configuration |
| `asr-only` | *(disabled)* | `Qwen/Qwen3-ASR-1.7B` | **~4 GB** | ~3.5 GB | ~40–110 ms/utterance | Cloud transcription only; vision handled locally or by another provider |

The installer also installs the `/usr/local/bin/blinkdive` CLI and stores a 256-bit `BLINKDIVE_API_KEY` in `/data/blinkdive-ai/.pairing.env` with `chmod 600` (never written to public logs).

---

## Step 3: Pair through the 5 security gates in BlinkDive

1. Open BlinkDive → **Settings → Models → Direct connections → InstaBox GPU → Connect**.
2. Enter the **Sandbox** (for example, `my-gpu-sandbox`) and **Port** (default `8000`).
3. Optionally click **Evaluate** to review the machine's GPU / VRAM / disk compatibility.
4. Click **Pair & connect**. BlinkDive runs the **5 security gates** in order:
   1. **Gate 1/5 (Account verification)**: Confirms you are legitimately signed in via `instabox whoami --json` (or a DPAPI-stored `ibk_` API key).
   2. **Gate 2/5 (Hardware evaluation)**: Reads GPU, VRAM, CPU, RAM, and free space on `/data`. If the machine is CPU-only or lacks VRAM or disk, BlinkDive immediately shows it as unusable and blocks installation.
   3. **Gate 3/5 (End-to-end encrypted SSH tunnel)**: Starts an SSH forwarding tunnel bound only to local `127.0.0.1`.
   4. **Gate 4/5 (Reverse device code with double confirmation)**: BlinkDive shows a one-time command:
      ```bash
      blinkdive pair - XXXX-XXXX
      ```
      Enter it **in the terminal of your own InstaBox machine**. The CLI asks for **two security confirmations**:
      - First: confirm you want to authorize this device. You must type an uppercase `Y`; any other input cancels automatically.
      - Second: a warning to **never enter someone else's authorization code**. Type uppercase `Y` again to proceed.
   5. **Gate 5/5 (Inline review card & model unlock)**: Settings expands a green review card showing the **account, sandbox, GPU, VRAM, model, and 16-character SHA-256 fingerprint**. After you click **Approve & use**, BlinkDive:
      - Stores the Bearer token encrypted with Windows DPAPI;
      - Sets **`InstaBox · <model>`** as the active model at the top of the `Models` page;
      - Loads the remote **Installed models on InstaBox** list (click `Use` to switch models instantly; **Add model** becomes available).

---

## Step 4: Disconnecting, switching models, and troubleshooting

- **Switch models**: Use the active-model dropdown at the top of **Models**, or click **Use** next to any entry in **Installed models on InstaBox**.
- **Disconnect**: Click **Disconnect** at the top (or quit BlinkDive). The SSH tunnel process tree is closed automatically.
- **Rotate the key**: Re-run `install-instabox.sh` on the InstaBox to immediately regenerate the 256-bit `BLINKDIVE_API_KEY`.
- **Check server health**:
  ```bash
  instabox exec <sandbox> -- 'curl -sS http://127.0.0.1:8000/health; echo ""; tail -n 30 /data/blinkdive-ai/logs/server.log'
  ```
- **Disk space**: Keep the Hugging Face cache, venv, and model files under `/data/blinkdive-ai` so they don't fill the root filesystem `/`.
- **Visual grounding & loop protection**: BlinkDive ships an English grounding skill ([`skills/blinkdive-grounding/SKILL.md`](../skills/blinkdive-grounding/SKILL.md)) plus repeat-click and scroll-edge circuit breakers. With `Qwen3-VL-8B-Instruct-FP8` connected, it can click color options precisely from screenshots and recognize the selected state `[SELECTED]`.
