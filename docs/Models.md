# Connect a model

Open **Settings…** from the menu bar / system tray icon or press **⌘,** (macOS) / **Ctrl+,** (Windows) in the command bar, then open **Models**.

BlinkDive uses **one active model** at a time as the single source of truth for questions, autonomous multi-step planning, and optional visual grounding. Switching models immediately updates routing without hidden overrides.

## Quick connections

| Connection | Platforms | Auth & storage | Best for |
| --- | --- | --- | --- |
| **ChatGPT** | macOS & Windows | Direct browser OAuth, or an explicit opt-in to reuse a local Codex login; tokens stored locally | Zero-API-key setup, conversational Q&A, and desktop task planning |
| **InstaBox GPU** | Windows and macOS | CLI sign-in or API key, SSH loopback tunnel, DPAPI or Keychain | [Deploy or connect](INSTABOX_REMOTE_SETUP.md) for Laya decisions, Qwen3-VL vision or Qwen3-ASR speech. See [GPU estimates](Model-Install-Pricing.md). |
| **300+ Providers** | Windows (models.dev directory) & macOS | Local Keychain (macOS) / Windows DPAPI | OpenAI, Anthropic, Google Gemini, OpenRouter, DeepSeek, Qwen/DashScope, Ollama, LM Studio, TypeSafe Jev, and custom endpoints |

## InstaBox model selection

Use **Connect** for an existing server. **Install selected model** downloads weights. **Deploy & connect** loads the tier and restarts the server. Only loaded desktop models have a **Use** action. The catalog keeps speech and desktop decisions separate.

Laya receives labels, recent history and the goal. It can select an offered action or ask for clarification. Use a vision model for screenshot analysis or a chat model for general questions. A Laya-only server can return HTTP 503 if a custom launcher sends it chat requests.

## Supported protocols

| Protocol | Example endpoint | Key header |
| --- | --- | --- |
| Chat Completions (OpenAI-compatible) | `http://127.0.0.1:11434/v1/chat/completions` | `Authorization: Bearer` |
| OpenAI Responses | `https://api.openai.com/v1/responses` | `Authorization: Bearer` |
| Anthropic Messages | `https://api.anthropic.com/v1/messages` | `x-api-key` |
| Gemini `generateContent` | `https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent` | `x-goog-api-key` |
| Ollama Chat | `http://127.0.0.1:11434/api/chat` | `Authorization: Bearer` (optional) |
| TypeSafe Jev (one control) | `https://api.typesafe.ai/v1/systemone` | `Authorization: Bearer` (required) |
| Laya (local decision model) | `http://127.0.0.1:8000/v1/systemone` | `Authorization: Bearer` (InstaBox tunnel) |
| Custom JSON adapter | `http://127.0.0.1:8080/plan` | `Authorization: Bearer` |

Use **HTTPS** for remote servers; **HTTP** is permitted on loopback (`127.0.0.1` / `localhost`). API keys are encrypted locally in the macOS Keychain or Windows DPAPI and never written to plain-text config or logs. **Disconnect** clears the active model connection (and tears down any active InstaBox SSH tunnel).

## Codex credentials and privacy

On first desktop setup, **Detected · not read** means BlinkDive checked that `~/.codex/auth.json` exists. Choose **Allow local Codex read** to reuse your existing login for ChatGPT planning and answers. You can skip access and keep using local commands. Manage access later in **Settings → Models**. Stored account secrets use the local Keychain or Windows DPAPI. ChatGPT authentication goes to OpenAI. You can also sign in directly through a browser.

Codex voice inside BlinkDive Live is a second recognition path: on-device speech still starts local actions while you talk, and ChatGPT transcription can refine the finished phrase after you opt in. Microphone audio for that pass goes to ChatGPT and is not stored by BlinkDive. On Windows, if ChatGPT transcription fails or returns no text, the same audio may be sent to the custom ASR endpoint configured in Settings.

## Pause and resume

During active desktop control, press **Space** (or your chosen pause key) once. With observation enabled, the pause observer tracks app and window switches and changes to selected visible control labels locally. It skips password fields and editable content. It does not log keystrokes or upload screenshots during the pause. On **Resume**, the next planning request can include a filtered summary. If you use a remote planner, the summary can go to that provider. Disable observation in Settings before a task if you prefer to leave this context out.

## Live voice engines

Open **Settings → General → Live** (macOS) or **Settings → Voice** (Windows):

- **BlinkDive Live** uses local recognition by default. With a loaded ASR model on Windows or macOS, enable **Use GPU speech recognition for BlinkDive Live** in the connected model list. Start a new voice session. Disconnecting turns GPU speech off.
- **Codex Live (ChatGPT Voice)** *(Windows)*: Routes BlinkDive's full-duplex open-mic streaming loop through your authenticated ChatGPT voice session for low-latency bilingual transcription. Supports continuous hands-free conversation so you can speak, interrupt, or steer mid-task.
- **Gemini Live**: Stores your Gemini API key locally (Keychain / DPAPI) and streams audio to Gemini while listening. Desktop actions still pass local window, target-visibility, secure-field, and confirmation policy checks before executing.

## Visual grounding & anti-loop guardrails

When a vision-capable model drives multi-step desktop control:

- **Qwen3-VL on Mac and Windows:** a dedicated current-window image path combines a clean screenshot with locally grounded control IDs and normalized coordinates. It re-observes on window changes and rejects stale coordinate plans. See [desktop upgrade QA](DESKTOP-UPGRADE-QA.md). Request formatting and synthetic coordinate handling have been tested; live model accuracy has not been benchmarked.
- Other Windows vision providers may still receive Set-of-Mark overlays.
- [Task experience](desktop-experience.md) can supply local advisory current IDs; no raw historical screen data is sent by the experience store.

- BlinkDive supplies a pure-English grounding prompt ([`skills/blinkdive-grounding/SKILL.md`](../skills/blinkdive-grounding/SKILL.md)), Set-of-Mark overlays aligned with per-monitor DPI coordinates, and UI Automation `[SELECTED]` state indicators.
- Programmatic circuit breakers stop repeat clicks on the same coordinate/control bucket, halt on scroll boundaries or consecutive no-change frames, and refuse "promise without action" replies.

## TypeSafe Jev

- **macOS**: Open **Settings… → Models**, select **TypeSafe Jev (one control)**, enter your TypeSafe API key, and choose **Apply**. Default model: `jev-1.14.0`.
- **Windows**: Open **Settings… → Models**, search **TypeSafe Jev**, enter your key (or set `TYPESAFE_API_KEY`), and choose **Use TypeSafe Jev**.

Try `Task Start a blank document` in a window containing **New Document**. When local matching needs help, BlinkDive sends the goal as `state` and visible control names as options in one [System One Choice](https://docs.typesafe.ai/primitives/choice) request. Screenshots and microphone audio stay out of the request. A `"none"` result or probability ≤ 50% stops the task.

## Desktop planning (label-only mode)

When using a text/chat model without Vision screenshots, unmatched `Task` goals (such as `Task change the theme to dark`) send your goal and current window control labels to the configured provider. A workflow response has this form:

```json
{"clicks":["Settings","Appearance","Dark"],"evidence":"Dark mode enabled"}
```

The planner may also return `{"question":"Which document?"}`. The first target must match one visible label exactly. A plan contains at most six distinct clicks and every transition is re-verified locally.

## Custom JSON adapter

Choose **Custom JSON adapter** for local inference libraries or custom orchestrators. Implement one `POST` endpoint accepting:

```json
{"model":"my-model","instructions":"…","observation":{"goal":"Start a blank document","labels":["New Document","Open","Export"]}}
```

For questions, `observation` contains `question` and optionally `previous` (`question` and `answer`). Return `{"answer":"Use File > Export."}` (up to 400 characters on one line), plus an optional `usage` object (`prompt_tokens`, `completion_tokens`, `prompt_tokens_details.cached_tokens`).
