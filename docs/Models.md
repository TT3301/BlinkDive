# Connect a model

Open **Settings…** from the menu bar icon or press **⌘,** in the command bar. Under **Models**, select a provider, fill in the fields shown and choose **Apply**. Use the exact model ID from the server, including any provider prefix. Earlier local port settings load as Chat Completions. Select **Test Model** to try a synthetic request for a blank document. This sends three sample labels and reports the selection without reading a window or clicking.

| Protocol | Example endpoint | Key header |
| --- | --- | --- |
| Chat Completions | `http://127.0.0.1:11434/v1/chat/completions` | Bearer |
| OpenAI Responses | `https://api.openai.com/v1/responses` | Bearer |
| Anthropic Messages | `https://api.anthropic.com/v1/messages` | x-api-key |
| Gemini generateContent | `https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent` | x-goog-api-key |
| Ollama Chat | `http://127.0.0.1:11434/api/chat` | Bearer |
| TypeSafe Jev (one control) | `https://api.typesafe.ai/v1/systemone` | Bearer (required) |
| Custom JSON adapter | `http://127.0.0.1:8080/plan` | Bearer |

For a hosted Chat Completions endpoint, use a full URL such as `https://api.commandcode.ai/provider/v1/chat/completions`. Use HTTPS for remote servers. HTTP is available on loopback. Enter the Gemini model ID without the `models/` prefix and keep the literal `{model}` in the endpoint. The endpoint is saved in preferences and must omit credentials, queries and fragments. API keys are stored in the macOS Keychain and restored on the next launch. **Disconnect** clears the configuration and the stored key. Changing the protocol or editing the endpoint clears the key field and turns off automatic planning.

## Live voice

Settings → General → Live offers two choices.

**BlinkDive Live** listens with the on-device recognizer. Speech can stop the next desktop action. Microphone audio stays on the computer.

**Gemini Live** is optional. Enter a Gemini API key in that section, then start dictation. The key is stored in the macOS Keychain. While Gemini Live is listening, microphone audio and text typed into the command bar are sent to Google. Spoken output plays locally with live captions. Screen context is off by default; enabling **Share screen context with Gemini** can send compressed window frames and concise visible text/control metadata to Google. Desktop actions are model tool calls, but BlinkDive still validates the active window, target visibility, secure text fields and confirmation policy locally before sending input. Speaking or interrupting stops pending output locally. If the session drops, BlinkDive tries to resume it before reporting an error.

## TypeSafe Jev

On macOS, open **Settings… → Models**, select **TypeSafe Jev (one control)**, enter a TypeSafe API key and choose **Apply**. The default model is `jev-1.14.0`. Select **Test Model** to check the connection with a synthetic goal. On Windows, follow the [Jev setup instructions](../Windows/README.md#typesafe-jev).

Try `Task Start a blank document` in a window containing **New Document**. If local matching needs help, BlinkDive sends the goal as `state` and visible control names as options in one [System One Choice question](https://docs.typesafe.ai/primitives/choice). The endpoint is fixed. Screenshots and microphone audio stay out of the request.

Jev can propose one control for review. A “none” selection or a selected probability of 50% or less stops the task. BlinkDive maps the option ID back to the original label and applies local checks before preview. The threshold is a client policy. Use a conversational model for **Ask**, follow-ups or multi-step planning.

## Desktop planning

By default only unmatched `Task` goals, such as `Task change the theme to dark`, send your request and current window text labels to the configured server. Explicit find commands stay local. The server's data handling policy applies. A workflow response has this form.

```json
{"clicks":["Settings","Appearance","Dark"],"evidence":"Dark mode enabled"}
```

The planner may also return `{"question":"Which document?"}`. The first target must match one visible label exactly. Review every proposed label. A plan contains at most six distinct clicks. The app checks each transition locally without another model call.

Enable **Plan unmatched requests without “Task”** for single-control selection. BlinkDive first checks whether any control could pass local validation. If none can, it asks for a more specific label locally. Otherwise the server receives the goal and eligible control labels, including alternatives for context. Return `{"target":"New Document"}` or a clarification question. A JSON string containing only the exact label also works.

Duplicate labels, checkboxes and generic dialog actions such as Cancel are excluded from model-selected single clicks. BlinkDive checks the proposed label against the request for supporting words, known aliases and conflicting actions. This can reject valid paraphrases. On confirmation, BlinkDive repeats the check against the current controls. For example, if a more specific Add Folder button appears, an earlier suggestion to click Add for that folder expires.

## Custom adapter

Choose **Custom JSON adapter** for models with other APIs, local inference libraries or a human operator. Implement one POST endpoint accepting the following shape. Pass the supplied instructions and observation to your runtime, translate its answer into the requested JSON object and return it directly as a 2xx JSON response. The adapter handles its own upstream authentication and protocol.

```json
{"model":"my-model","instructions":"…","observation":{"goal":"Start a blank document","labels":["New Document","Open","Export"]}}
```

For questions, the observation contains `question` and optionally `previous` with the last `question` and `answer`. Return `{"answer":"Use File > Export."}` with up to 400 characters on one line.

The response can include an optional `usage` object with `prompt_tokens`, `completion_tokens` and `prompt_tokens_details.cached_tokens`. Omit unavailable counts. Model support depends on the runtime returning a valid decision for the requested mode.
