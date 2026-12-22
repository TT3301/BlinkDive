using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal sealed record InstaBoxMachine(string Id, string Name, string State, string Template, string Vcpus, string Gpu)
{
    internal string DisplayName => string.IsNullOrWhiteSpace(Name) ? Id : Name;

    internal bool IsRunning => State.ToLowerInvariant() is "running" or "ready" or "started";

    internal string Detail
    {
        get
        {
            var parts = new List<string>();
            if (!string.IsNullOrWhiteSpace(State)) parts.Add(State);
            if (!string.IsNullOrWhiteSpace(Gpu)) parts.Add(Gpu);
            if (!string.IsNullOrWhiteSpace(Vcpus)) parts.Add(Vcpus + " vCPU");
            return string.Join(" · ", parts);
        }
    }
}

internal static class InstaBoxFleet
{
    private static readonly Regex NamePattern = new(@"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$", RegexOptions.CultureInvariant);

    internal static IReadOnlyList<InstaBoxMachine> ParseMachines(string json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        using var doc = JsonDocument.Parse(json);
        return Rows(doc.RootElement).Select(ParseMachine).OfType<InstaBoxMachine>().ToArray();
    }

    internal static string[] CreateArguments(string name, string template)
    {
        string safe = name.Trim();
        if (!NamePattern.IsMatch(safe))
            throw new InvalidOperationException("Use a short machine name with letters, digits, '.', '_' or '-'.");
        var args = new List<string> { "create", "--name", safe, "--json", "--queue" };
        string selector = template.Trim();
        if (selector.Length > 0)
            args.AddRange(["--gpu", selector]);
        return args.ToArray();
    }

    internal static IReadOnlyList<(string Id, string Label)> ParseGpuTypes(string page)
    {
        var found = new List<(string Id, string Label)>();
        if (!string.IsNullOrWhiteSpace(page))
        {
            foreach (Match match in Regex.Matches(page, @"([A-Za-z0-9][A-Za-z0-9 .+\-]{2,80})\s*\((?:<code>)?`?([a-z0-9]+)`?(?:</code>)?\)"))
            {
                string id = match.Groups[2].Value;
                string label = match.Groups[1].Value.Trim();
                if (id is "l4" or "h100" or "a100" or "t4" or "rtx5090" or "rtx4090" or "pro6000"
                    && found.All(item => item.Id != id))
                    found.Add((id, ShortGpuLabel(id, label)));
            }
        }
        if (found.Count > 0) return found;
        return
        [
            ("l4", "NVIDIA L4"),
            ("h100", "NVIDIA H100"),
            ("pro6000", "RTX PRO 6000"),
            ("a100", "NVIDIA A100"),
            ("rtx5090", "RTX 5090"),
            ("rtx4090", "RTX 4090"),
            ("t4", "Tesla T4")
        ];
    }

    private static string ShortGpuLabel(string id, string label)
    {
        return id switch
        {
            "l4" => "NVIDIA L4",
            "h100" => "NVIDIA H100",
            "pro6000" => "RTX PRO 6000",
            "a100" => "NVIDIA A100",
            "rtx5090" => "RTX 5090",
            "rtx4090" => "RTX 4090",
            "t4" => "Tesla T4",
            _ => string.IsNullOrWhiteSpace(label) ? id : label
        };
    }

    internal static string? JobId(string json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            foreach (string key in new[] { "jobId", "id", "job" })
            {
                if (root.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String)
                {
                    string text = value.GetString()?.Trim() ?? "";
                    if (text.Length > 0) return text;
                }
            }
        }
        catch (JsonException) { }
        return null;
    }

    private static IEnumerable<JsonElement> Rows(JsonElement root)
    {
        if (root.ValueKind == JsonValueKind.Array) return root.EnumerateArray().ToArray();
        if (root.ValueKind != JsonValueKind.Object) return [];
        foreach (string key in new[] { "machines", "data", "sandboxes" })
        {
            if (root.TryGetProperty(key, out var array) && array.ValueKind == JsonValueKind.Array)
                return array.EnumerateArray().ToArray();
        }
        if (root.TryGetProperty("id", out _) || root.TryGetProperty("name", out _))
            return [root];
        return [];
    }

    private static InstaBoxMachine? ParseMachine(JsonElement item)
    {
        if (item.ValueKind != JsonValueKind.Object) return null;
        string id = Text(item, "id") ?? Text(item, "machineId") ?? "";
        string name = Text(item, "name") ?? "";
        if (id.Length == 0 && name.Length == 0) return null;
        string state = Text(item, "state") ?? Text(item, "status") ?? "unknown";
        string template = Text(item, "template") ?? Nested(item, "template", "id") ?? Nested(item, "spec", "template") ?? "";
        string vcpus = Text(item, "vcpus") ?? Nested(item, "spec", "vcpus") ?? "";
        string gpu = Text(item, "gpu") ?? Nested(item, "spec", "gpuType") ?? Nested(item, "spec", "gpu") ?? "";
        return new InstaBoxMachine(id.Length == 0 ? name : id, name, state, template, vcpus, gpu);
    }

    private static string? Text(JsonElement item, string name)
    {
        if (!item.TryGetProperty(name, out var value)) return null;
        string text = value.ValueKind switch
        {
            JsonValueKind.String => value.GetString() ?? "",
            JsonValueKind.Number => value.ToString(),
            _ => ""
        };
        text = text.Trim();
        return text.Length == 0 ? null : text;
    }

    private static string? Nested(JsonElement item, string parent, string name)
    {
        if (!item.TryGetProperty(parent, out var child) || child.ValueKind != JsonValueKind.Object) return null;
        return Text(child, name);
    }
}
