using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

namespace BlinkDive;

internal sealed record VisionAction(
    string Action,
    int? ElementId = null,
    int? X = null,
    int? Y = null,
    string? App = null,
    string? Text = null,
    string? Key = null,
    string? Direction = null,
    string? Label = null,
    string? Reason = null,
    string? Summary = null,
    string? Question = null);

internal interface IDesktopPlanner
{
    bool NeedsImage { get; }
    Task<VisionAction> NextActionAsync(string goal, string windowProcess, string windowTitle,
        IReadOnlyList<IndexedElement> elements, string pngBase64, IReadOnlyList<string> recentHistory,
        CancellationToken token, Rect captureRect, int imageWidth, int imageHeight);
}

/// <summary>
/// High-accuracy multimodal planner client for OpenAI-compatible Vision APIs
/// (via local loopback tunnel or HTTPS VLM endpoint).
/// Combines a crisp Set-of-Mark annotated screenshot with snapshot-scoped #N elements.
/// </summary>
internal sealed class VisionPlanner : IDesktopPlanner
{
    public bool NeedsImage => true;
    internal bool IsQwen3Vision => IsQwen3VisionModel(model);
    internal static bool IsQwen3VisionModel(string name) =>
        name.Contains("qwen3", StringComparison.OrdinalIgnoreCase) &&
        (name.Contains("vl", StringComparison.OrdinalIgnoreCase) || name.Contains("vision", StringComparison.OrdinalIgnoreCase));
    private const string QwenPrompt = """
        Qwen3-VL receives a clean image of exactly one window. Its relative coordinates
        are integers 1..999 for each axis, never absolute pixels. Prefer exact #id
        from the accompanying list; use click_point only for unindexed visual targets.
        A different display requires focus_window, using app "window:<handle>" from
        the supplied window inventory; then wait for a new observation.
        Return a single JSON action. A successful request is not evidence of completion.
        """;
    private const string SystemPrompt = GroundingSkill.VisionAgentPrompt;

    private readonly Uri endpoint;
    private readonly string model;
    private readonly string? apiKey;
    private readonly HttpClient client;

    public VisionPlanner(string url, string model, string? apiKey = null, HttpClient? client = null)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) ||
            (uri.Scheme != "https" && !(uri.Scheme == "http" && uri.IsLoopback)) ||
            uri.UserInfo.Length != 0 || uri.Fragment.Length != 0 || uri.Query.Length != 0)
            throw new InvalidOperationException("Use an HTTPS vision endpoint or a local loopback URL.");
        if (string.IsNullOrWhiteSpace(model) || model.Any(char.IsControl) || model.Length > 128)
            throw new InvalidOperationException("Enter a valid vision model ID.");
        endpoint = uri;
        this.model = model;
        this.apiKey = apiKey;
        this.client = client ?? ChatModel.Client;
    }

    public async Task<VisionAction> NextActionAsync(
        string goal,
        string windowProcess,
        string windowTitle,
        IReadOnlyList<IndexedElement> elements,
        string pngBase64,
        IReadOnlyList<string> recentHistory,
        CancellationToken token,
        Rect captureRect = default,
        int imageWidth = 0,
        int imageHeight = 0)
    {
        var candidates = GroundingSkill.RankCandidates(goal, elements, captureRect, maxCount: 8);
        string? viewportHint = GroundingSkill.BuildViewportHint(goal, elements, candidates);
        var candidateLines = candidates
            .Select(c => $"#{c.Id} [{c.Role}] {c.Text} ({c.Pos}, x={c.X}, y={c.Y}{(c.Selected == true ? ", [SELECTED]" : "")})")
            .ToArray();
        var elementLines = elements.Take(120)
            .Select(e =>
            {
                var n = ScreenVerify.ScreenPointToNorm1000(captureRect, e.Target.Center);
                return $"#{e.Index} [{e.Role}] {e.Name} ({n.X},{n.Y}{(e.Target.Checked == true ? ", [SELECTED]" : "")})";
            })
            .ToArray();
        string userText =
            $"Goal: {goal}\n" +
            $"Window: {windowProcess} — {windowTitle}\n" +
            (viewportHint != null ? $"ViewportHint: {viewportHint}\n" : "") +
            (candidateLines.Length > 0 ? $"topCandidates:\n{string.Join("\n", candidateLines)}\n" : "") +
            (recentHistory.Count > 0 ? $"Conversation & recent steps:\n{string.Join("\n", recentHistory.TakeLast(10))}\n" : "") +
            $"Elements:\n{(elementLines.Length > 0 ? string.Join("\n", elementLines) : "(none indexed — use click_point norm1000 or scroll/launch)")}";

        for (int attempt = 0; attempt < 2; attempt++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, endpoint);
            if (!string.IsNullOrWhiteSpace(apiKey))
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
            request.Content = JsonContent.Create(new
            {
                model,
                temperature = 0.0,
                max_tokens = IsQwen3Vision ? (model.Contains("32b", StringComparison.OrdinalIgnoreCase) ? 384 : 256) : 320,
                messages = new object[]
                {
                    new { role = "system", content = IsQwen3Vision ? SystemPrompt + "\n" + QwenPrompt : SystemPrompt },
                    new { role = "user", content = new object[]
                        {
                            new { type = "text", text = userText },
                            new { type = "image_url", image_url = new { url = $"data:image/png;base64,{pngBase64}" } }
                        }
                    }
                }
            });

            using var response = await client.SendAsync(request, token);
            if ((int)response.StatusCode is 502 or 503 or 504 && attempt == 0)
            {
                await Task.Delay(350, token);
                continue;
            }
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException($"Vision planner failed (HTTP {(int)response.StatusCode}).");
            var root = await response.Content.ReadFromJsonAsync<JsonElement>(token);
            var reply = ChatModel.ParseReply(root);
            return ParseAction(reply.Text, imageWidth, imageHeight, strictNormalized: IsQwen3Vision);
        }
        throw new InvalidOperationException("Vision planner unavailable.");
    }

    internal static VisionAction ParseAction(string raw, int imageWidth = 0, int imageHeight = 0, bool strictNormalized = false)
    {
        string text = GroundingSkill.ExtractJsonObject(raw);
        int start = text.IndexOf('{');
        int end = text.LastIndexOf('}');
        if (start < 0 || end <= start)
        {
            if (!string.IsNullOrWhiteSpace(text))
                return new VisionAction(Action: "reply", Text: text);
            throw new InvalidOperationException("Vision planner returned an empty response.");
        }
        text = text[start..(end + 1)];

        using var doc = JsonDocument.Parse(text, new JsonDocumentOptions { AllowDuplicateProperties = false });
        var obj = doc.RootElement;
        if (obj.ValueKind != JsonValueKind.Object)
            throw new InvalidOperationException("Vision planner returned an invalid action object.");
        string rawAction = GroundingSkill.ReadStringFlexible(obj, "action", "tool", "type") ?? "";
        if (rawAction.Length == 0)
            throw new InvalidOperationException("Vision planner returned an invalid action object.");

        string action = GroundingSkill.NormalizeVisionActionName(rawAction);
        int? rawX = GroundingSkill.ReadIntFlexible(obj, "x", "px");
        int? rawY = GroundingSkill.ReadIntFlexible(obj, "y", "py");
        if (strictNormalized && action == "click_point" && (rawX is not (>= 1 and <= 999) || rawY is not (>= 1 and <= 999)))
            throw new InvalidOperationException("Qwen3-VL must return relative integer coordinates from 1 to 999.");
        var normPt = action == "click_point" ? GroundingSkill.NormalizeVisionPoint(rawX, rawY, imageWidth, imageHeight) : null;

        var parsed = new VisionAction(
            Action: action,
            ElementId: GroundingSkill.ReadIntFlexible(obj, "id", "element_id", "target_id", "elementId"),
            X: normPt?.NormX ?? rawX,
            Y: normPt?.NormY ?? rawY,
            App: GroundingSkill.ReadStringFlexible(obj, "app", "application"),
            Text: obj.TryGetProperty("text", out var tv) && tv.ValueKind == JsonValueKind.String ? tv.GetString() : null,
            Key: GroundingSkill.ReadStringFlexible(obj, "key", "keys", "shortcut"),
            Direction: GroundingSkill.ReadStringFlexible(obj, "direction", "dir")?.ToLowerInvariant(),
            Label: GroundingSkill.ReadStringFlexible(obj, "label"),
            Reason: GroundingSkill.ReadStringFlexible(obj, "reason"),
            Summary: GroundingSkill.ReadStringFlexible(obj, "summary"),
            Question: GroundingSkill.ReadStringFlexible(obj, "question"));

        return action switch
        {
            "reply" when !string.IsNullOrWhiteSpace(parsed.Text ?? parsed.Summary) => parsed,
            "open_url" when !string.IsNullOrWhiteSpace(parsed.Text ?? parsed.App ?? GroundingSkill.ReadStringFlexible(obj, "url", "href")) =>
                parsed with { Text = GroundingSkill.ReadStringFlexible(obj, "url", "href") ?? parsed.Text ?? parsed.App },
            "click_element" when parsed.ElementId is > 0 => parsed,
            "click_point" when parsed.X is >= 0 and <= 1000 && parsed.Y is >= 0 and <= 1000 => parsed,
            "launch" when !string.IsNullOrWhiteSpace(parsed.App) => parsed,
            "focus_window" when strictNormalized && !string.IsNullOrWhiteSpace(parsed.App) => parsed,
            "type" when !string.IsNullOrEmpty(parsed.Text) && parsed.Text!.Length <= 200 => parsed,
            "press" when !string.IsNullOrWhiteSpace(parsed.Key) => parsed,
            "scroll" when parsed.Direction is "up" or "down" => parsed,
            "done" or "ask" => parsed,
            _ => throw new InvalidOperationException($"Unsupported or incomplete vision action: {action}")
        };
    }

    internal static Command ToCommand(VisionAction action) => action.Action switch
    {
        "launch" => new Command(Operation.Launch, action.App!.Trim()),
        "click_element" => new Command(Operation.Click, $"#{action.ElementId!.Value}") { ElementIndex = action.ElementId.Value },
        "click_point" => new Command(Operation.Click, string.IsNullOrWhiteSpace(action.Label) ? $"point ({action.X}, {action.Y})" : action.Label!.Trim())
        {
            PointX = action.X!.Value,
            PointY = action.Y!.Value
        },
        "type" => new Command(Operation.Type, action.Text!),
        "press" => Command.Parse("Press " + action.Key!.Trim()),
        "scroll" => new Command(Operation.Scroll, action.Direction!),
        _ => throw new InvalidOperationException($"Action {action.Action} does not map to an executable command.")
    };
}
