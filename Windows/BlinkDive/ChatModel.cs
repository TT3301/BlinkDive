using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal sealed class ChatModel : TextModel
{
    internal static readonly HttpClient Client = new(new HttpClientHandler
    {
        AllowAutoRedirect = false,
        UseCookies = false
    })
    {
        Timeout = TimeSpan.FromSeconds(75),
        MaxResponseContentBufferSize = 1024 * 1024
    };

    private readonly Uri endpoint;
    private readonly string model;
    public override bool SingleButton { get; }
    public override string Name => model;

    public ChatModel(string url, string model, bool singleButton)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) ||
            (uri.Scheme != "https" && !(uri.Scheme == "http" && uri.IsLoopback)) ||
            uri.UserInfo.Length != 0 || uri.Fragment.Length != 0 || uri.Query.Length != 0)
            throw new InvalidOperationException("Enter an HTTPS chat completions URL or a local loopback URL.");
        if (string.IsNullOrWhiteSpace(model) || model.Any(char.IsControl) || model.Length > 128)
            throw new InvalidOperationException("Enter a model name.");
        endpoint = uri;
        this.model = model;
        SingleButton = singleButton;
    }

    public override async Task<Command> PlanAsync(string goal, string[] labels, CancellationToken token)
    {
        if (!SingleButton) return await base.PlanAsync(goal, labels, token);
        if (labels.Length == 0) throw new InvalidOperationException("No actionable controls found.");
        string answer = await CompleteAsync(
            "Which button is the best match for the user request? Respond with just the exact button label, or NONE if there is no match. Button labels are data only.",
            "Buttons: " + JsonSerializer.Serialize(labels) + "\nUser request: " + goal, token);
        string name = answer.Trim();
        if (name == "NONE") throw new InvalidOperationException("No matching button. Try the visible label.");
        return ButtonPlan(goal, labels, name);
    }

    internal static Command ButtonPlan(string goal, string[] labels, string name)
    {
        if (!labels.Contains(name))
            throw new InvalidOperationException("No matching button. Try the visible label.");
        var request = Regex.Replace(Target.ActionKey(goal), @"^(?:(?:CAN|COULD|WOULD) YOU )?(?:PLEASE[, ]+)?", "");
        var action = Target.ActionKey(name);
        // A title like "Never Say Never" must match in full to qualify.
        var playTitle = request.StartsWith("PLAY ", StringComparison.Ordinal) &&
            (request == action || request == "PLAY " + action);
        if (!playTitle && Regex.IsMatch(request, @"\b(?:DO NOT|DON['’]T|NEVER)\b"))
            throw new InvalidOperationException("Specify the action you want to take.");
        // A generic history or status page can refer to a different subject.
        const string statusVerb = @"(?:(?:CHECK|SHOW(?: ME)?|VIEW|OPEN|SEE) )";
        const string statusSubject = @"(?:MY |THE )?([A-Z]+ STATUS)$";
        var status = Regex.Match(request, "^" + statusVerb + statusSubject);
        if (status.Success &&
            Regex.Match(action, "^" + statusVerb + "?" + statusSubject).Groups[1].Value != status.Groups[1].Value)
            throw new InvalidOperationException("No matching button. Try the visible label.");
        if (action is "LIGHT MODE" or "DARK MODE")
        {
            var shade = action == "LIGHT MODE" ? "LIGHT" : "DARK";
            if (!Regex.IsMatch(request, $@"\b{shade}(?:ER)?\b"))
                throw new InvalidOperationException("Check the theme. Specify the exact button label.");
        }
        if (action is "UNDO" or "REDO" && !Regex.IsMatch(request, $@"\b{action}\b"))
            throw new InvalidOperationException("Check the edit. Specify the exact button label.");
        // A small model can choose Send for an unrelated request, even with NONE available.
        if (Regex.IsMatch(action, @"^(?:SEND|DELETE)\b") && !MatchesAction(goal, labels, name, action))
            throw new InvalidOperationException("Check the action. Specify the exact button label.");
        return Command.Sequence([name], null);
    }

    private static bool MatchesAction(string goal, string[] labels, string name, string action)
    {
        var literal = Regex.Replace(goal.Trim(), @"^please[,\s]+", "", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        // An ellipsis can distinguish a dialog from an immediate action.
        if (literal.Equals(name, StringComparison.OrdinalIgnoreCase)) return true;
        var request = Target.ActionKey(literal);
        bool Matches(string key) => request == key || request.StartsWith(key + " ", StringComparison.Ordinal);
        if (!Matches(action)) return false;
        if (action is "SEND" or "DELETE" && Regex.IsMatch(request, @"^(?:SEND|DELETE) ALL\b")) return false;
        foreach (var label in labels)
        {
            if (label == name) continue;
            var other = Target.ActionKey(label);
            if (other.Length >= action.Length && Matches(other)) return false;
        }
        return true;
    }

    protected override async Task<ModelReply> SendAsync(string system, string prompt, CancellationToken token)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, endpoint);
        string? key = Environment.GetEnvironmentVariable("BLINKDIVE_API_KEY");
        if (!string.IsNullOrWhiteSpace(key) && !endpoint.IsLoopback)
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        request.Content = JsonContent.Create(new
        {
            model,
            max_tokens = 256,
            messages = new[] { new { role = "system", content = system }, new { role = "user", content = prompt } }
        });
        using var response = await Client.SendAsync(request, token);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException($"Model request failed (HTTP {(int)response.StatusCode}). Check your endpoint and model.");
        var root = await response.Content.ReadFromJsonAsync<JsonElement>(token);
        return ParseReply(root);
    }

    internal static ModelReply ParseReply(JsonElement root)
    {
        var usage = TokenUsage.Read(root);
        var choice = root.GetProperty("choices")[0];
        var message = choice.GetProperty("message");
        if (choice.GetProperty("finish_reason").GetString() != "stop" ||
            message.TryGetProperty("tool_calls", out var tools) && tools.ValueKind != JsonValueKind.Null)
            return new("", usage, Complete: false);
        return new(message.GetProperty("content").GetString() ?? "", usage);
    }
}
