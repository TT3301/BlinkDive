using System.Text;
using System.Text.Json;

namespace BlinkDive;

// Each MCP client starts a private stdio process. Only tool calls create a window.
internal sealed class CodexTools
{
    private const string GuideUri = "blinkdive://commands";
    private const string Guide = "Use desktop_action with one command. Click Settings, Scroll down, Scroll up or Type hello. For a sequence, use Click Settings then click Dark then verify Dark mode enabled. Use exact labels in one window. Never send secrets. Review locally and check the window before retrying.";
    private readonly StreamWriter output = new(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true };
    private CancellationTokenSource? pending;
    private JsonElement pendingId;
    private readonly LiveGate completed = new();

    public static void Run()
    {
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var server = new CodexTools();
        app.Startup += async (_, _) =>
        {
            using var input = new StreamReader(Console.OpenStandardInput(), Encoding.UTF8);
            try
            {
                while (await Task.Run(input.ReadLine) is string line)
                {
                    try
                    {
                        using var message = JsonDocument.Parse(line);
                        server.Receive(message.RootElement);
                    }
                    catch (JsonException) { server.Error(null, -32700, "Parse error"); }
                    // JsonDocument defers validation of escaped UTF-16 until string access.
                    catch (InvalidOperationException) { server.Error(null, -32600, "Invalid request"); }
                }
            }
            catch (IOException) { /* Codex closed the pipe. */ }
            finally
            {
                server.pending?.Cancel();
                app.Shutdown();
            }
        };
        app.Run();
    }

    private void Write(object message)
    {
        try { output.WriteLine(JsonSerializer.Serialize(message)); }
        catch (IOException)
        {
            // A tool completion may race Codex closing its end of the pipe.
            pending?.Cancel();
            Application.Current.Shutdown();
        }
    }

    private void Reply(JsonElement id, object result) =>
        Write(new { jsonrpc = "2.0", id, result });

    private void Error(JsonElement? id, int code, string message) =>
        Write(new { jsonrpc = "2.0", id, error = new { code, message } });

    private void Result(JsonElement id, string text, bool isError) =>
        Reply(id, new { content = new[] { new { type = "text", text } }, isError });

    private static JsonElement Field(JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var value) ? value : default;

    private static string? Text(JsonElement element) =>
        element.ValueKind == JsonValueKind.String ? element.GetString() : null;

    private void Receive(JsonElement message)
    {
        var method = Text(Field(message, "method"));
        if (Text(Field(message, "jsonrpc")) != "2.0" || method == null)
        {
            Error(null, -32600, "Invalid request");
            return;
        }
        var id = Field(message, "id");
        var parameters = Field(message, "params");
        if (id.ValueKind == JsonValueKind.Undefined)
        {
            if (method == "notifications/cancelled" && pending != null &&
                Field(parameters, "requestId") is { ValueKind: JsonValueKind.String or JsonValueKind.Number } requestId &&
                JsonElement.DeepEquals(requestId, pendingId)) pending.Cancel();
            return;
        }
        if (id.ValueKind != JsonValueKind.String && !(id.ValueKind == JsonValueKind.Number && id.TryGetInt64(out _)))
        {
            Error(null, -32600, "Invalid request ID");
            return;
        }
        if (parameters.ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Object))
        {
            Error(id, -32602, "Expected an object for params");
            return;
        }

        switch (method)
        {
            case "initialize":
                var version = Text(Field(parameters, "protocolVersion"));
                Reply(id, new
                {
                    protocolVersion = version is "2024-11-05" or "2025-03-26" or "2025-06-18" ? version : "2025-11-25",
                    capabilities = new { tools = new { }, resources = new { } },
                    serverInfo = new { name = "blinkdive", version = "1.0.0" }
                });
                break;
            case "ping": Reply(id, new { }); break;
            case "resources/list":
                Reply(id, new { resources = new[] { new { uri = GuideUri, name = "BlinkDive commands", mimeType = "text/plain" } } });
                break;
            case "resources/templates/list":
                Reply(id, new { resourceTemplates = Array.Empty<object>() });
                break;
            case "resources/read":
                if (Text(Field(parameters, "uri")) is not string uri) Error(id, -32602, "Expected a resource URI");
                else if (uri != GuideUri) Error(id, -32002, "Resource not found");
                else Reply(id, new { contents = new[] { new { uri, mimeType = "text/plain", text = Guide } } });
                break;
            case "tools/list":
                Reply(id, new { tools = new[] { new
                {
                    name = "desktop_action",
                    description = "Use BlinkDive for a user-requested click, scroll or text entry in a desktop window. The user chooses the window and confirms locally. Never send secrets. Check the result before retrying.",
                    inputSchema = new
                    {
                        type = "object", additionalProperties = false, required = new[] { "command" },
                        properties = new { command = new
                        {
                            type = "string", maxLength = 500,
                            description = "Click Settings, Click Settings then click Dark then verify Dark mode enabled, Scroll down, Scroll up, or Type hello. Use exact visible labels."
                        } }
                    }
                } } });
                break;
            case "tools/call":
                var args = Field(parameters, "arguments");
                if (Text(Field(parameters, "name")) != "desktop_action" ||
                    Text(Field(args, "command")) is not { Length: > 0 and <= 500 } command ||
                    args.EnumerateObject().Count() != 1)
                    Error(id, -32602, "Expected desktop_action with a single command");
                else if (pending != null) Result(id, "Another action is pending.", true);
                else if (ToolKey(id) is string key && completed.Seen(key))
                    Result(id, "Already completed. Check the window before retrying.", true);
                else Call(id.Clone(), command, ToolKey(id));
                break;
            default: Error(id, -32601, "Method not found"); break;
        }
    }

    private static string? ToolKey(JsonElement id) =>
        id.ValueKind is JsonValueKind.String or JsonValueKind.Number ? id.GetRawText() : null;

    private async void Call(JsonElement id, string text, string? key)
    {
        using var request = new CancellationTokenSource(TimeSpan.FromSeconds(50));
        pending = request;
        pendingId = id;
        var succeeded = false;
        try
        {
            if (text.Any(char.IsControl))
                throw new InvalidOperationException("Use a single line.");
            var command = Command.Parse(text);
            if (command.Kind is not (Operation.Click or Operation.Scroll or Operation.Type))
                throw new InvalidOperationException("Use Click, Scroll or Type.");
            var result = await new CodexReview().RunAsync(command, request.Token);
            succeeded = true;
            Result(id, result, false);
        }
        catch (OperationCanceledException) { Result(id, "Stopped or timed out. Check the window before retrying.", true); }
        catch (InvalidOperationException error) { Result(id, error.Message, true); }
        catch (Exception) { Result(id, "Could not complete the action. Check the window.", true); }
        finally
        {
            if (succeeded && key != null) completed.Claim(key);
            pending = null;
        }
    }
}
