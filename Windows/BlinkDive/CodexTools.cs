using System.Text;
using System.Text.Json;

namespace BlinkDive;

// Each MCP client starts a private stdio process. Session authorization lets an
// AI agent observe, launch/switch windows, and execute verified steps without
// per-action popups stealing focus.
internal sealed class CodexTools
{
    private const string GuideUri = "blinkdive://commands";
    private const string Guide =
        "Workflow: (1) Call session_manage with action='start' (scope='desktop' or 'window') so the user authorizes once. " +
        "(2) Use list_windows, select_window, or launch_app to target an installed application such as Chrome; website addresses belong in the url parameter. Observe the current window before opening an on-screen control. " +
        "(3) Use observe_window to inspect title, controls, OCR text, and a PNG screenshot. " +
        "(4) Use desktop_action with commands like 'Click New tab', 'Press Ctrl+L', 'Type https://example.com', 'Press Enter', " +
        "'Scroll down', 'Scroll up', 'Click point 500 250', or 'Click Settings then click Dark then verify Dark mode enabled'. " +
        "Every action returns before/after frame diff verification and an explicit reason on failure or no visible change. " +
        "(5) Use action_status to inspect recent results, and session_manage(action='end') when done. Never send secrets." +
        GroundingSkill.McpGroundingAppendix;

    private readonly StreamWriter output = new(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true };
    private readonly ControlSession session = new();
    private readonly AgentOverlay agentOverlay = new();
    private ElementSnapshot? lastSnapshot;
    private CancellationTokenSource? pending;
    private JsonElement pendingId;
    private readonly LiveGate completed = new();

    public static void Run()
    {
        StartupLog.RecordEnvironment("mcp");
        StartupLog.InstallHandlers(null, interactive: false);
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        StartupLog.InstallHandlers(app, interactive: false);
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
                    catch (InvalidOperationException) { server.Error(null, -32600, "Invalid request"); }
                }
            }
            catch (IOException) { /* Client closed the pipe. */ }
            finally
            {
                server.pending?.Cancel();
                server.session.End();
                server.agentOverlay.Close();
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
            pending?.Cancel();
            session.End();
            Application.Current.Shutdown();
        }
    }

    private void Reply(JsonElement id, object result) =>
        Write(new { jsonrpc = "2.0", id, result });

    private void Error(JsonElement? id, int code, string message) =>
        Write(new { jsonrpc = "2.0", id, error = new { code, message } });

    private void TextResult(JsonElement id, string text, bool isError) =>
        Reply(id, new { content = new object[] { new { type = "text", text } }, isError });

    private void JsonResult(JsonElement id, object payload, bool isError = false, string? pngBase64 = null)
    {
        var content = new List<object>
        {
            new { type = "text", text = JsonSerializer.Serialize(payload) }
        };
        if (!string.IsNullOrEmpty(pngBase64))
            content.Add(new { type = "image", data = pngBase64, mimeType = "image/png" });
        Reply(id, new { content, isError });
    }

    private static JsonElement Field(JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var value) ? value : default;

    private static string? Text(JsonElement element) =>
        element.ValueKind == JsonValueKind.String ? element.GetString() : null;

    private static bool? Bool(JsonElement element) =>
        element.ValueKind is JsonValueKind.True or JsonValueKind.False ? element.GetBoolean() : null;

    private static long? Long(JsonElement element) =>
        element.ValueKind == JsonValueKind.Number && element.TryGetInt64(out long v) ? v : null;

    private static bool ValidateAllowedKeys(JsonElement obj, HashSet<string> allowed)
    {
        if (obj.ValueKind == JsonValueKind.Undefined) return true;
        if (obj.ValueKind != JsonValueKind.Object) return false;
        foreach (var prop in obj.EnumerateObject())
        {
            if (!allowed.Contains(prop.Name)) return false;
        }
        return true;
    }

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
                Reply(id, new { tools = ToolDefinitions() });
                break;
            case "tools/call":
                DispatchTool(id, parameters);
                break;
            default: Error(id, -32601, "Method not found"); break;
        }
    }

    private static object[] ToolDefinitions() =>
    [
        new
        {
            name = "session_manage",
            description = "Start, inspect, or end a one-time user-authorized desktop control session so subsequent actions run without per-step popups.",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                required = new[] { "action" },
                properties = new
                {
                    action = new { type = "string", @enum = new[] { "start", "status", "end" } },
                    scope = new { type = "string", @enum = new[] { "desktop", "window" } },
                    hwnd = new { type = "integer" },
                    match = new { type = "string", maxLength = 200 },
                    ttlMinutes = new { type = "integer", minimum = 1, maximum = 120 },
                    reason = new { type = "string", maxLength = 300 }
                }
            }
        },
        new
        {
            name = "list_windows",
            description = "List visible top-level desktop windows (excluding BlinkDive itself).",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                properties = new
                {
                    filter = new { type = "string", maxLength = 200 }
                }
            }
        },
        new
        {
            name = "select_window",
            description = "Restore, focus, and select a target desktop window by hwnd or title/process match.",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                properties = new
                {
                    hwnd = new { type = "integer" },
                    match = new { type = "string", maxLength = 200 }
                }
            }
        },
        new
        {
            name = "launch_app",
            description = "Launch or switch to an exact installed application (e.g. Chrome, Edge, Firefox, Notepad). Do not pass a website name as app. Use open_url for websites, or supply URL with an explicit browser app.",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                required = new[] { "app" },
                properties = new
                {
                    app = new { type = "string", maxLength = 300 },
                    url = new { type = "string", maxLength = 1000 },
                    newWindow = new { type = "boolean" },
                    timeoutMs = new { type = "integer", minimum = 1000, maximum = 30000 },
                    select = new { type = "boolean" }
                }
            }
        },
        new
        {
            name = "open_url",
            description = "Open a validated HTTP(S) address or exact known website in the selected/current browser; verify the actual destination address. Never launches a website as a desktop app.",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                required = new[] { "url" },
                properties = new
                {
                    url = new { type = "string", maxLength = 2048 }
                }
            }
        },
        new
        {
            name = "observe_window",
            description = "Capture the target window without stealing focus: metadata, actionable UI controls, optional OCR text, and optional PNG screenshot.",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                properties = new
                {
                    hwnd = new { type = "integer" },
                    includeImage = new { type = "boolean" },
                    annotated = new { type = "boolean" },
                    includeControls = new { type = "boolean" },
                    includeOcr = new { type = "boolean" },
                    maxWidth = new { type = "integer", minimum = 320, maximum = 2560 }
                }
            }
        },
        new
        {
            name = "desktop_action",
            description = "Execute a desktop command (Click, Press, Type, Scroll, Open URL, Click point x y, or multi-step sequence). Uses the active authorized session without per-step popups, or prompts once otherwise. Returns before/after screen verification.",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                required = new[] { "command" },
                properties = new
                {
                    command = new { type = "string", maxLength = 500 },
                    hwnd = new { type = "integer" },
                    verify = new { type = "boolean" },
                    includeImage = new { type = "boolean" }
                }
            }
        },
        new
        {
            name = "action_status",
            description = "Inspect the active control session, latest action verification result, and recent action history.",
            inputSchema = new
            {
                type = "object",
                additionalProperties = false,
                properties = new
                {
                    historyLimit = new { type = "integer", minimum = 0, maximum = 20 }
                }
            }
        }
    ];

    private void DispatchTool(JsonElement id, JsonElement parameters)
    {
        string? name = Text(Field(parameters, "name"));
        var args = Field(parameters, "arguments");
        // Static discovery and status remain available so MCP clients
        // receive a structured error rather than a broken stdio handshake.
        // No window metadata, input, or session authorization before setup.
        if (StartSetup.ShouldShow() && name is ("select_window" or "launch_app" or "open_url" or "observe_window"))
        {
            TextResult(id, "Open BlinkDive and complete the first-run guide before using MCP.", true);
            return;
        }
        switch (name)
        {
            case "session_manage":
                if (!ValidateAllowedKeys(args, ["action", "scope", "hwnd", "match", "ttlMinutes", "reason"]) ||
                    Text(Field(args, "action")) is not ("start" or "status" or "end"))
                {
                    Error(id, -32602, "Expected session_manage with action start|status|end");
                    return;
                }
                HandleSessionManage(id.Clone(), args.Clone());
                break;

            case "list_windows":
                if (!ValidateAllowedKeys(args, ["filter"]))
                {
                    Error(id, -32602, "Invalid list_windows arguments");
                    return;
                }
                if (StartSetup.ShouldShow())
                {
                    JsonResult(id, new { windows = Array.Empty<object>(), setupRequired = true });
                    return;
                }
                var windows = FrontWindow.ListWindows(Text(Field(args, "filter")));
                JsonResult(id, new
                {
                    setupRequired = false,
                    windows = windows.Select(w => new
                    {
                        hwnd = w.Hwnd,
                        pid = w.Pid,
                        process = w.Process,
                        title = w.Title,
                        bounds = new { x = w.Bounds.X, y = w.Bounds.Y, width = w.Bounds.Width, height = w.Bounds.Height },
                        minimized = w.Minimized,
                        active = w.Active
                    })
                });
                break;

            case "select_window":
                if (!ValidateAllowedKeys(args, ["hwnd", "match"]) ||
                    (Long(Field(args, "hwnd")) == null && string.IsNullOrWhiteSpace(Text(Field(args, "match")))))
                {
                    Error(id, -32602, "Expected select_window with hwnd or match");
                    return;
                }
                RunExclusive(id.Clone(), async ct =>
                {
                    if (!session.IsActive)
                        throw new InvalidOperationException("Start a control session first via session_manage(action='start').");
                    if (session.Scope != "desktop")
                        throw new InvalidOperationException("Current session is window-scoped; start a desktop session to switch windows.");
                    var found = FrontWindow.FindWindow(Long(Field(args, "hwnd")), Text(Field(args, "match")))
                        ?? throw new InvalidOperationException("No matching window found.");
                    var win = await FrontWindow.ActivateWindowAsync((nint)found.Hwnd, ct);
                    session.SelectWindow(win);
                    return (WindowPayload(win, true), null);
                });
                break;

            case "open_url":
                if (!ValidateAllowedKeys(args, ["url"]) ||
                    Text(Field(args, "url")) is not { Length: > 0 and <= 2048 } destination)
                {
                    Error(id, -32602, "Expected open_url with a website name or HTTP(S) URL.");
                    return;
                }
                RunExclusive(id.Clone(), async ct =>
                {
                    if (!session.IsActive)
                        throw new InvalidOperationException("Start a control session before navigating.");
                    if (Preferences.Read("GuideMode",0)==1)
                        throw new InvalidOperationException("Guide mode does not navigate.");
                    string url = TargetClassifier.ResolveSite(destination)?.HomeUrl ??
                        throw new InvalidOperationException("Give a valid HTTP(S) website address.");
                    var front = session.ResolveTargetWindow(null);
                    if (session.Scope != "desktop" && (front == null || !session.Allows(front) || !AppLauncher.IsBrowser(front.ProcessName)))
                        throw new InvalidOperationException("Current session is restricted to a non-browser window.");
                    var opened = await BrowserNavigation.NavigateAsync(url,front,ct);
                    if (!session.Allows(opened) && session.Scope != "desktop")
                        throw new InvalidOperationException("Navigation left the authorized window.");
                    session.SelectWindow(opened);
                    lastSnapshot = null;
                    return (new { ok = true, verifiedAddress = true, window = WindowPayload(opened,true) }, null);
                });
                break;

            case "launch_app":
                if (!ValidateAllowedKeys(args, ["app", "url", "newWindow", "timeoutMs", "select"]) ||
                    Text(Field(args, "app")) is not { Length: > 0 and <= 300 } appName)
                {
                    Error(id, -32602, "Expected launch_app with app");
                    return;
                }
                RunExclusive(id.Clone(), async ct =>
                {
                    if (!session.IsActive)
                        throw new InvalidOperationException("Start a desktop control session first via session_manage(action='start', scope='desktop').");
                    if (session.Scope != "desktop")
                        throw new InvalidOperationException("Current session is window-scoped; start a desktop session to launch apps.");
                    if (Preferences.Read("GuideMode",0)==1)
                        throw new InvalidOperationException("Guide mode does not launch apps.");
                    if (!AppLauncher.CanResolveOrRunning(appName))
                        throw new InvalidOperationException("No exact installed app matches this name; use open_url for websites.");
                    int timeoutMs = (int)Math.Clamp(Long(Field(args, "timeoutMs")) ?? 10000, 1000, 30000);
                    var (win, launched) = await AppLauncher.LaunchOrSwitchAsync(
                        appName,
                        Text(Field(args, "url")),
                        Bool(Field(args, "newWindow")) ?? false,
                        TimeSpan.FromMilliseconds(timeoutMs),
                        ct);
                    if (Bool(Field(args, "select")) ?? true) session.SelectWindow(win);
                    return (new
                    {
                        launched,
                        hwnd = win.Handle.ToInt64(),
                        pid = win.Pid,
                        process = win.ProcessName,
                        title = win.Title,
                        bounds = new { x = win.Bounds.X, y = win.Bounds.Y, width = win.Bounds.Width, height = win.Bounds.Height }
                    }, null);
                });
                break;

            case "observe_window":
                if (!ValidateAllowedKeys(args, ["hwnd", "includeImage", "annotated", "includeControls", "includeOcr", "maxWidth"]))
                {
                    Error(id, -32602, "Invalid observe_window arguments");
                    return;
                }
                RunExclusive(id.Clone(), async ct =>
                {
                    if (!session.IsActive)
                        throw new InvalidOperationException("Start a control session first via session_manage(action='start') before observing windows.");
                    var win = ResolveObserveWindow(Long(Field(args, "hwnd")));
                    if (session.Scope == "window" && session.TargetHwnd is { } bound && bound != win.Handle)
                        throw new InvalidOperationException("Current session is scoped to a different window.");
                    bool includeImage = Bool(Field(args, "includeImage")) ?? true;
                    bool annotated = Bool(Field(args, "annotated")) ?? true;
                    bool includeControls = Bool(Field(args, "includeControls")) ?? true;
                    bool includeOcr = Bool(Field(args, "includeOcr")) ?? false;
                    int maxWidth = (int)Math.Clamp(Long(Field(args, "maxWidth")) ?? 1600, 320, 2560);

                    bool minimized = Native.IsIconic(win.Handle);
                    var rawTargets = new List<Target>();
                    if (includeControls && !minimized)
                    {
                        try { rawTargets.AddRange(await win.ReadControlsSnapshotAsync(ct)); }
                        catch (Exception) when (!ct.IsCancellationRequested) { }
                    }

                    var ocrTargets = new List<Target>();
                    if (includeOcr && !minimized)
                    {
                        try
                        {
                            ocrTargets = await Vision.WordsAsync(win, new Command(Operation.Find, ""), ct);
                            rawTargets.AddRange(ocrTargets);
                        }
                        catch (Exception) when (!ct.IsCancellationRequested) { }
                    }

                    var snapshot = ElementSnapshot.Build(win.Handle.ToInt64(), "", rawTargets, maxElements: 140);
                    (string Base64Png, int Width, int Height, string Hash, Rect CaptureRect)? image = null;
                    if (includeImage && !minimized)
                    {
                        image = annotated && snapshot.Elements.Count > 0
                            ? SetOfMark.CaptureAnnotatedPngBase64(win, snapshot, maxWidth)
                            : ScreenVerify.CapturePngBase64(win, maxWidth);
                    }
                    Rect normRect = image?.CaptureRect is { IsEmpty: false } cr ? cr : ScreenVerify.VisibleRectFor(win);
                    if (normRect.IsEmpty) normRect = win.Bounds;
                    lastSnapshot = new ElementSnapshot(win.Handle.ToInt64(), image?.Hash ?? "", snapshot.Elements, normRect);

                    var elements = snapshot.Elements.Select(e =>
                    {
                        var norm = ScreenVerify.ScreenPointToNorm1000(normRect, e.Target.Center);
                        return new
                        {
                            id = $"#{e.Index}",
                            index = e.Index,
                            name = e.Name,
                            role = e.Role,
                            checkedState = e.Target.Checked,
                            bounds = new { x = Math.Round(e.Box.X), y = Math.Round(e.Box.Y), width = Math.Round(e.Box.Width), height = Math.Round(e.Box.Height) },
                            centerNorm1000 = normRect.Width > 0 && normRect.Height > 0 ? new { x = norm.X, y = norm.Y } : null
                        };
                    }).ToArray();

                    return (new
                    {
                        hwnd = win.Handle.ToInt64(),
                        pid = win.Pid,
                        process = win.ProcessName,
                        title = win.Title,
                        minimized,
                        annotated = annotated && includeImage && !minimized && snapshot.Elements.Count > 0,
                        isForeground = Native.GetForegroundWindow() == win.Handle,
                        bounds = new { x = win.Bounds.X, y = win.Bounds.Y, width = win.Bounds.Width, height = win.Bounds.Height },
                        frameHash = image?.Hash,
                        imageWidth = image?.Width,
                        imageHeight = image?.Height,
                        controlCount = elements.Length,
                        elements,
                        ocrLines = ocrTargets.Take(120).Select(t => t.Name).ToArray(),
                        note = minimized ? "Window is minimized. Call select_window to restore and capture it." : null
                    }, image?.Base64Png);
                });
                break;

            case "desktop_action":
                if (!ValidateAllowedKeys(args, ["command", "hwnd", "verify", "includeImage"]) ||
                    Text(Field(args, "command")) is not { Length: > 0 and <= 500 } command)
                {
                    Error(id, -32602, "Expected desktop_action with a valid command");
                    return;
                }
                if (StartSetup.ShouldShow())
                    TextResult(id, "Open BlinkDive and complete the first-run guide before using MCP.", true);
                else if (pending != null) TextResult(id, "Another action is pending.", true);
                else if (ToolKey(id) is string key && completed.Seen(key))
                    TextResult(id, "Already completed. Check the window before retrying.", true);
                else CallDesktopAction(id.Clone(), command, Long(Field(args, "hwnd")), Bool(Field(args, "verify")) ?? true, Bool(Field(args, "includeImage")) ?? false, ToolKey(id));
                break;

            case "action_status":
                if (!ValidateAllowedKeys(args, ["historyLimit"]))
                {
                    Error(id, -32602, "Invalid action_status arguments");
                    return;
                }
                int limit = (int)Math.Clamp(Long(Field(args, "historyLimit")) ?? 5, 0, 20);
                JsonResult(id, session.StatusPayload(limit));
                break;

            default:
                Error(id, -32602, $"Unknown tool: {name}");
                break;
        }
    }

    private FrontWindow ResolveObserveWindow(long? hwnd)
    {
        if (hwnd is > 0)
            return FrontWindow.ReadAllowMinimized((nint)hwnd.Value)
                ?? throw new InvalidOperationException($"Window {hwnd.Value} is not available.");
        if (session.IsActive && session.TargetHwnd is { } selected && FrontWindow.ReadAllowMinimized(selected) is { } live)
            return live;
        return FrontWindow.Current()
            ?? throw new InvalidOperationException("No active desktop window found. Pass hwnd or call list_windows.");
    }

    private static object WindowPayload(FrontWindow win, bool active) => new
    {
        hwnd = win.Handle.ToInt64(),
        pid = win.Pid,
        process = win.ProcessName,
        title = win.Title,
        bounds = new { x = win.Bounds.X, y = win.Bounds.Y, width = win.Bounds.Width, height = win.Bounds.Height },
        active
    };

    private void HandleSessionManage(JsonElement id, JsonElement args)
    {
        string action = Text(Field(args, "action"))!;
        if (action == "status")
        {
            JsonResult(id, session.StatusPayload());
            return;
        }
        if (action == "end")
        {
            session.End();
            JsonResult(id, session.StatusPayload());
            return;
        }
        if (StartSetup.ShouldShow())
        {
            TextResult(id, "Open BlinkDive and complete the first-run guide before using MCP.", true);
            return;
        }
        RunExclusive(id, async ct =>
        {
            string scope = Text(Field(args, "scope")) ?? "desktop";
            int ttlMinutes = (int)Math.Clamp(Long(Field(args, "ttlMinutes")) ?? 15, 1, 120);
            string? reason = Text(Field(args, "reason"));
            FrontWindow? target = null;
            if (Long(Field(args, "hwnd")) is { } hwnd || !string.IsNullOrWhiteSpace(Text(Field(args, "match"))))
            {
                var found = FrontWindow.FindWindow(Long(Field(args, "hwnd")), Text(Field(args, "match")))
                    ?? throw new InvalidOperationException("Requested window not found.");
                target = FrontWindow.ReadAllowMinimized((nint)found.Hwnd);
            }
            else if (scope == "window")
            {
                target = FrontWindow.Current()
                    ?? throw new InvalidOperationException("Focus or specify a window for scope='window'.");
            }

            bool allowed = await SessionGrantWindow.PromptAsync(scope, target, ttlMinutes, reason, ct);
            if (!allowed) return (new { active = false, granted = false, reason = "User denied session authorization." }, null);
            session.Start(scope, target, TimeSpan.FromMinutes(ttlMinutes));
            if (target != null)
            {
                try { await FrontWindow.ActivateWindowAsync(target.Handle, ct); }
                catch (InvalidOperationException) { /* Non-fatal if user wants to pick next. */ }
            }
            return (session.StatusPayload(), null);
        });
    }

    private async void RunExclusive(JsonElement id, Func<CancellationToken, Task<(object Payload, string? PngBase64)>> work)
    {
        if (pending != null)
        {
            TextResult(id, "Another action is pending.", true);
            return;
        }
        using var request = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        pending = request;
        pendingId = id;
        try
        {
            var (payload, png) = await work(request.Token);
            JsonResult(id, payload, isError: false, pngBase64: png);
        }
        catch (OperationCanceledException)
        {
            JsonResult(id, new { ok = false, reason = "Operation cancelled or timed out." }, isError: true);
        }
        catch (InvalidOperationException error)
        {
            JsonResult(id, new { ok = false, reason = error.Message }, isError: true);
        }
        catch (Exception error)
        {
            StartupLog.Write("mcp:tool", error);
            JsonResult(id, new { ok = false, reason = $"{error.GetType().Name}: {error.Message}" }, isError: true);
        }
        finally
        {
            pending = null;
        }
    }

    private static string? ToolKey(JsonElement id) =>
        id.ValueKind is JsonValueKind.String or JsonValueKind.Number ? id.GetRawText() : null;

    private async void CallDesktopAction(JsonElement id, string text, long? hwnd, bool verify, bool includeImage, string? key)
    {
        using var request = new CancellationTokenSource(TimeSpan.FromSeconds(50));
        pending = request;
        pendingId = id;
        var watch = Stopwatch.StartNew();
        var succeeded = false;
        FrontWindow? activeWindow = null;
        try
        {
            if (text.Any(char.IsControl))
                throw new InvalidOperationException("Use a single line.");
            var command = Command.Parse(text);
            if (command.Kind is not (Operation.Click or Operation.Scroll or Operation.Type or Operation.Press or Operation.Open or Operation.Launch))
                throw new InvalidOperationException("Use Click, Click #N, Click point x y, Press, Type, Scroll, Open URL, or Launch app.");

            if (!session.IsActive)
            {
                string message = await new CodexReview().RunAsync(command, request.Token);
                succeeded = true;
                var record = new ActionRecord(
                    Guid.NewGuid().ToString("N")[..8], text, true, false, false, 0, false,
                    "", "", "", "", message, "Executed with manual review (no session active).",
                    watch.ElapsedMilliseconds, null, null, DateTimeOffset.UtcNow);
                session.Record(record);
                JsonResult(id, record);
                return;
            }

            if (command.Kind == Operation.Launch)
            {
                if (session.Scope != "desktop")
                    throw new InvalidOperationException("Current session is window-scoped; start a desktop session to launch/switch apps.");
                var (opened, launched) = await AppLauncher.LaunchOrSwitchAsync(
                    command.Text, url: null, newWindow: false, TimeSpan.FromSeconds(10), request.Token);
                session.SelectWindow(opened);
                lastSnapshot = null;
                succeeded = true;
                var launchRecord = new ActionRecord(
                    Guid.NewGuid().ToString("N")[..8], text, true, true, true, 100, true,
                    "", opened.Title, "", "", launched ? $"Launched {opened.ProcessName}." : $"Switched to {opened.ProcessName}.",
                    null, watch.ElapsedMilliseconds, opened.Handle.ToInt64(), opened.ProcessName, DateTimeOffset.UtcNow);
                session.Record(launchRecord);
                JsonResult(id, launchRecord, isError: false, pngBase64: includeImage ? ScreenVerify.CapturePngBase64(opened)?.Base64Png : null);
                return;
            }

            // Inside an authorized session, never pop up Preview/Confirm.
            if (command.Kind == Operation.Open)
            {
                var beforeWin = session.ResolveTargetWindow(hwnd);
                var beforeSnap = beforeWin != null ? ScreenVerify.Capture(beforeWin) : null;
                if (session.Scope != "desktop" && (beforeWin == null || !session.Allows(beforeWin) || !AppLauncher.IsBrowser(beforeWin.ProcessName)))
                    throw new InvalidOperationException("Current session is restricted to a non-browser window.");
                if (Preferences.Read("GuideMode",0)==1)
                    throw new InvalidOperationException("Guide mode does not navigate.");
                var afterWin = await BrowserNavigation.NavigateAsync(command.Text,beforeWin,request.Token);
                session.SelectWindow(afterWin);
                var afterSnap = afterWin != null ? ScreenVerify.Capture(afterWin) : null;
                var diff = ScreenVerify.Compare(beforeSnap, afterSnap);
                succeeded = true;
                var record = new ActionRecord(
                    Guid.NewGuid().ToString("N")[..8], text, true, true, diff.ScreenChanged,
                    diff.PixelDiffPercent, diff.TitleChanged, diff.TitleBefore, diff.TitleAfter,
                    diff.BeforeHash, diff.AfterHash, $"Verified destination address {command.Text}.",
                    diff.ScreenChanged ? null : "Address verified; page loading was not independently verified.",
                    watch.ElapsedMilliseconds, afterWin?.Handle.ToInt64(), afterWin?.ProcessName, DateTimeOffset.UtcNow);
                session.Record(record);
                JsonResult(id, record, isError: false, pngBase64: includeImage && afterWin != null ? ScreenVerify.CapturePngBase64(afterWin)?.Base64Png : null);
                return;
            }

            activeWindow = session.ResolveTargetWindow(hwnd)
                ?? throw new InvalidOperationException("No target window selected. Call list_windows/select_window or launch_app first.");
            if (!session.Allows(activeWindow))
                throw new InvalidOperationException("Target window is outside the authorized session scope.");

            activeWindow = await FrontWindow.ActivateWindowAsync(activeWindow.Handle, request.Token);
            session.SelectWindow(activeWindow);

            var before = verify ? ScreenVerify.Capture(activeWindow) : null;
            string resultMessage;
            if (command.ElementIndex is { } elementIndex)
            {
                var snapshot = lastSnapshot
                    ?? throw new InvalidOperationException("No element snapshot available. Call observe_window first.");
                var resolved = snapshot.Resolve(elementIndex, activeWindow.Handle.ToInt64())
                    ?? throw new InvalidOperationException($"Element #{elementIndex} was not found in the latest snapshot.");
                agentOverlay.ShowTarget(resolved.Box, $"#{elementIndex} · {resolved.Name}", guideMode: false, animate: true, hideAfterMs: 900);
                await activeWindow.ClickPointDirectAsync(resolved.Center, () =>
                {
                    if (!session.IsActive || !session.Allows(activeWindow))
                        throw new OperationCanceledException();
                }, request.Token);
                lastSnapshot = null;
                resultMessage = $"Clicked #{elementIndex} ({resolved.Name}).";
            }
            else if (command.Kind == Operation.Type)
            {
                try
                {
                    var proposal = await Review.PrepareAsync(command, activeWindow, null, request.Token);
                    proposal.AllowDispatch = () => session.IsActive && session.Allows(activeWindow);
                    resultMessage = await proposal.RunAsync(_ => { }, request.Token);
                }
                catch (InvalidOperationException error) when (error.Message.Contains("editable", StringComparison.OrdinalIgnoreCase))
                {
                    // Chromium omnibox and custom web inputs may omit ValuePattern; keep password blocking enforced.
                    await activeWindow.TypeDirectAsync(command.Text, () =>
                    {
                        if (!session.IsActive || !session.Allows(activeWindow))
                            throw new OperationCanceledException();
                    }, request.Token);
                    resultMessage = "Text sent.";
                }
                lastSnapshot = null;
            }
            else
            {
                Review proposal;
                try
                {
                    proposal = await Review.PrepareAsync(command, activeWindow, null, request.Token);
                }
                catch (InvalidOperationException error) when (command.Kind == Operation.Click &&
                    error.Data.Contains("BlinkDive.NoMatch") &&
                    FrontWindow.FindWindow(null, command.Text) != null)
                {
                    throw new InvalidOperationException(
                        $"“{command.Text}” is an open window, not a control inside “{activeWindow.ProcessName}”. Call select_window or launch_app to switch to it.");
                }
                if (proposal.TargetBounds is Rect targetBox)
                    agentOverlay.ShowTarget(targetBox, command.Summary, guideMode: false, animate: true, hideAfterMs: 900);
                proposal.AllowDispatch = () => session.IsActive && session.Allows(activeWindow);
                resultMessage = await proposal.RunAsync(_ => { }, request.Token);
                lastSnapshot = null;
            }

            FrameDiff frameDiff = new(false, 0, false, before?.Title ?? activeWindow.Title, activeWindow.Title, before?.Hash ?? "", "");
            if (verify)
            {
                await Task.Delay(command.Kind == Operation.Click ? 260 : 180, request.Token);
                var refreshed = activeWindow.Refresh() ?? activeWindow;
                var after = ScreenVerify.Capture(refreshed);
                frameDiff = ScreenVerify.Compare(before, after);
            }

            bool verified = command.Evidence != null || !verify || frameDiff.ScreenChanged;
            string? reason = !verify || verified ? null
                : "Input was delivered, but no visual or title change was detected (end of page, unfocused target, or static control).";

            succeeded = true;
            var actionRecord = new ActionRecord(
                Guid.NewGuid().ToString("N")[..8], text, true, verified, frameDiff.ScreenChanged,
                frameDiff.PixelDiffPercent, frameDiff.TitleChanged, frameDiff.TitleBefore, frameDiff.TitleAfter,
                frameDiff.BeforeHash, frameDiff.AfterHash, resultMessage, reason,
                watch.ElapsedMilliseconds, activeWindow.Handle.ToInt64(), activeWindow.ProcessName, DateTimeOffset.UtcNow);
            session.Record(actionRecord);

            string? png = includeImage ? ScreenVerify.CapturePngBase64(activeWindow)?.Base64Png : null;
            JsonResult(id, actionRecord, isError: false, pngBase64: png);
        }
        catch (OperationCanceledException)
        {
            var record = new ActionRecord(
                Guid.NewGuid().ToString("N")[..8], text, false, false, false, 0, false,
                "", "", "", "", "Stopped or timed out.", "Check the window before retrying.",
                watch.ElapsedMilliseconds, activeWindow?.Handle.ToInt64(), activeWindow?.ProcessName, DateTimeOffset.UtcNow);
            session.Record(record);
            JsonResult(id, record, isError: true);
        }
        catch (InvalidOperationException error)
        {
            var record = new ActionRecord(
                Guid.NewGuid().ToString("N")[..8], text, false, false, false, 0, false,
                "", "", "", "", error.Message, error.Message,
                watch.ElapsedMilliseconds, activeWindow?.Handle.ToInt64(), activeWindow?.ProcessName, DateTimeOffset.UtcNow);
            session.Record(record);
            JsonResult(id, record, isError: true);
        }
        catch (Exception error)
        {
            StartupLog.Write("mcp:desktop_action", error);
            var record = new ActionRecord(
                Guid.NewGuid().ToString("N")[..8], text, false, false, false, 0, false,
                "", "", "", "", "Could not complete the action.", $"{error.GetType().Name}: {error.Message}",
                watch.ElapsedMilliseconds, activeWindow?.Handle.ToInt64(), activeWindow?.ProcessName, DateTimeOffset.UtcNow);
            session.Record(record);
            JsonResult(id, record, isError: true);
        }
        finally
        {
            if (succeeded && key != null) completed.Claim(key);
            pending = null;
        }
    }
}
