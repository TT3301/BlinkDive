using System.Text;
using System.Text.Json;

namespace BlinkDive;

internal sealed record Exchange(string Question, string Answer);

internal sealed class Codex(string executable) : TextModel
{
    public override string Name => "Codex";
    public string Model { get; set; } = "Codex default";

    public static string Locate()
    {
        foreach (var entry in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            var folder = entry.Trim().Trim('"');
            if (!Path.IsPathFullyQualified(folder)) continue;
            var binary = Path.Combine(folder, "codex.exe");
            if (File.Exists(binary)) return binary;
            // npm's Windows shim is a batch file. Launch its native binary directly.
            var modules = Path.Combine(folder, "node_modules", "@openai");
            foreach (var parent in new[] { modules, Path.Combine(modules, "codex", "node_modules", "@openai") })
            {
                var vendor = Path.Combine(parent, "codex-win32-x64", "vendor", "x86_64-pc-windows-msvc");
                foreach (var sub in new[] { "bin", "codex" })
                {
                    binary = Path.Combine(vendor, sub, "codex.exe");
                    if (File.Exists(binary)) return binary;
                }
            }
        }
        throw new InvalidOperationException("Install Codex CLI on PATH and restart BlinkDive.");
    }

    public async Task<string[]> ConnectAsync(CancellationToken token, Action? signingIn = null)
    {
        try { await RunAsync(["login", "status"], null, token); }
        catch (CliFailure) when (signingIn != null)
        {
            token.ThrowIfCancellationRequested();
            signingIn();
            await RunAsync(["login"], null, token, 180);
            await RunAsync(["login", "status"], null, token);
        }

        // Bundled model discovery is optional on older CLI versions.
        try
        {
            string catalog = await RunAsync(["debug", "models", "--bundled"], null, token);
            using var document = JsonDocument.Parse(catalog);
            return document.RootElement.GetProperty("models").EnumerateArray()
                .Where(m => m.GetProperty("visibility").GetString() == "list")
                .Select(m => m.GetProperty("slug").GetString()!).Prepend(Model).Distinct().ToArray();
        }
        catch (Exception error) when (error is InvalidOperationException or JsonException or KeyNotFoundException)
        {
            return [Model];
        }
    }

    public async Task RegisterAsync(string app, CancellationToken token)
    {
        await RunAsync(["mcp", "add", "blinkdive", "--", app, "--mcp"], null, token);
    }

    private sealed class CliFailure() : InvalidOperationException(
        "Check your Codex login, model access and CLI version.");

    protected override async Task<ModelReply> SendAsync(string system, string prompt, CancellationToken token)
    {
        var args = new List<string>
        {
            "exec", "--json", "--ephemeral", "--ignore-user-config", "--ignore-rules",
            "--skip-git-repo-check", "--sandbox", "read-only", "--enable", "skip_host_skill_discovery",
            "-c", "web_search=\"disabled\"", "-c", "approval_policy=\"never\"",
            "-c", "project_doc_max_bytes=0", "-c", "memories.use_memories=false"
        };
        foreach (string feature in new[] { "shell_tool", "unified_exec", "apps", "plugins", "multi_agent",
                   "browser_use", "computer_use", "view_image", "image_generation", "hooks" })
            args.AddRange(["--disable", feature]);
        if (Model != "Codex default") args.AddRange(["--model", Model]);
        args.Add("-");
        var output = await RunAsync(args, "Reply with text only. Do not use tools or read files.\n" + system + "\n" + prompt, token);
        return ParseReply(output);
    }

    internal static string ReadAnswer(string output) => ParseReply(output).Text;

    internal static ModelReply ParseReply(string output)
    {
        TokenUsage? usage = null;
        string? answer = null;
        bool done = false;
        foreach (var line in output.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            using var doc = JsonDocument.Parse(line);
            var evt = doc.RootElement;
            switch (evt.GetProperty("type").GetString())
            {
                case "item.completed":
                    var item = evt.GetProperty("item");
                    if (item.TryGetProperty("type", out var typeProp) && typeProp.GetString() == "agent_message" &&
                        item.TryGetProperty("text", out var textProp) && textProp.ValueKind == JsonValueKind.String)
                    {
                        answer = textProp.GetString();
                    }
                    break;
                case "turn.failed": throw new InvalidOperationException("Codex could not complete the request.");
                case "turn.completed":
                    usage = TokenUsage.Read(evt);
                    done = true;
                    break;
            }
        }
        if (!done || string.IsNullOrWhiteSpace(answer) || answer.Length > 4000)
            throw new InvalidOperationException("Missing or oversized Codex reply. Try a shorter question.");
        return new(answer, usage);
    }

    private async Task<string> RunAsync(IEnumerable<string> args, string? input, CancellationToken token, int? seconds = null)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token, Lifetime);
        timeout.CancelAfter(TimeSpan.FromSeconds(seconds ?? (input == null ? 15 : 75)));
        var directory = Directory.CreateTempSubdirectory("BlinkDive-");
        try
        {
            var start = new ProcessStartInfo(executable)
            {
                UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = directory.FullName,
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
                StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8
            };
            start.Environment.Remove("OPENAI_API_KEY");
            start.Environment.Remove("CODEX_API_KEY");
            start.Environment.Remove("BLINKDIVE_API_KEY");
            foreach (var arg in args) start.ArgumentList.Add(arg);
            using var process = Process.Start(start) ?? throw new InvalidOperationException("Cannot start Codex.");
            using var abort = timeout.Token.Register(() =>
            {
                try { process.Kill(entireProcessTree: true); }
                catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
            });
            var output = process.StandardOutput.ReadToEndAsync(timeout.Token);
            var errors = process.StandardError.BaseStream.CopyToAsync(Stream.Null, timeout.Token);
            if (input != null) await process.StandardInput.WriteAsync(input.AsMemory(), timeout.Token);
            process.StandardInput.Close();
            await process.WaitForExitAsync(timeout.Token);
            await errors;
            if (process.ExitCode != 0)
                throw new CliFailure();
            return await output;
        }
        finally
        {
            try { directory.Delete(true); }
            catch (IOException) { }
        }
    }

}
