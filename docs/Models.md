# Connect a model

Open **Settings…** from the menu bar icon or press **⌘,** in the command bar. Select the protocol, enter the full POST endpoint and model ID, then apply. Use the exact ID from the server, including any provider prefix. Earlier local port settings load as Chat Completions. Select **Test Model with Sample Labels** to try a synthetic request for a blank document. This sends three sample labels and reports the selection without reading a window or clicking.

| Protocol | Example endpoint | Optional key header |
| --- | --- | --- |
| Chat Completions | `http://127.0.0.1:11434/v1/chat/completions` | Bearer |
| OpenAI Responses | `https://api.openai.com/v1/responses` | Bearer |
| Anthropic Messages | `https://api.anthropic.com/v1/messages` | x-api-key |
| Gemini generateContent | `https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent` | x-goog-api-key |
| Ollama Chat | `http://127.0.0.1:11434/api/chat` | Bearer |
| Custom JSON adapter | `http://127.0.0.1:8080/plan` | Bearer |

For a hosted Chat Completions endpoint, use a full URL such as `https://api.commandcode.ai/provider/v1/chat/completions`. Use HTTPS for remote servers. HTTP is available on loopback. Enter the Gemini model ID without the `models/` prefix and keep the literal `{model}` in the endpoint. The endpoint is saved in preferences and must omit credentials, queries and fragments. Enter the key separately each time you launch or reapply settings. **Disconnect** clears the configuration. Changing the protocol or editing the endpoint clears the key field and turns off automatic planning.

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
