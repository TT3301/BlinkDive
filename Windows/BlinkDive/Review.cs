namespace BlinkDive;

// A proposal owns the window snapshot and can be consumed once, even on failure.
internal sealed class Review(Command command, FrontWindow window, Target? initial, string? editor,
                             TimeProvider? time = null)
{
    private readonly long created = (time ?? TimeProvider.System).GetTimestamp();
    private int consumed;
    public Command Command => command;
    public FrontWindow Window => window;
    public Target? Initial => initial;
    public bool Expired => (time ?? TimeProvider.System).GetElapsedTime(created) >= TimeSpan.FromSeconds(12);

    public static async Task<Review> PrepareAsync(Command command, FrontWindow window, Codex? model, CancellationToken token)
    {
        window.RequireFront();
        if (command.Kind == Operation.Type) return new(command, window, null, await window.FocusedEditorAsync(token));
        if (command.Kind == Operation.Scroll) return new(command, window, null, null);
        var labels = await window.ObserveAsync(command, token);
        if (command.Kind == Operation.Task)
        {
            if (model == null) throw new InvalidOperationException("Connect Codex to plan a task.");
            // Only actionable names go to the model. Never include pixels or edit values.
            var names = labels.Where(t => t.Role is "Button" or "Hyperlink" or "TabItem" or "CheckBox"
                                          or "RadioButton" or "MenuItem" or "SplitButton")
                .Select(t => t.Name).Where(n => !n.Any(char.IsControl)).Take(150).ToArray();
            command = await model.PlanAsync(command.Text, names, token);
            var proposed = First(command, labels);
            labels = await window.ObserveAsync(command, token);
            if (!proposed.Matches(First(command, labels)))
                throw new InvalidOperationException("Window changed during planning. Preview again.");
        }
        token.ThrowIfCancellationRequested();
        window.RequireFront();
        return new(command, window, First(command, labels), null);
    }

    internal static Target First(Command command, List<Target> labels)
    {
        var match = Target.Resolve(command.Text, labels, command.Kind == Operation.Find,
            command.Steps != null || command.Kind == Operation.Follow)
            ?? throw new InvalidOperationException("No match. Try the full visible label.");
        if (command.Steps != null)
        {
            foreach (string later in command.Steps.Skip(1).Append(command.Evidence).OfType<string>())
                RequireAbsent(later, labels);
        }
        return match;
    }

    private static void RequireAbsent(string name, List<Target> labels)
    {
        if (Target.Resolve(name, labels) != null)
            throw new InvalidOperationException($"“{name}” was already visible. Stopped.");
    }

    public async Task<string> RunAsync(Action<string> progress, CancellationToken token)
    {
        if (Interlocked.Exchange(ref consumed, 1) != 0 || Expired || command.Kind == Operation.Find)
            throw new InvalidOperationException("Preview expired.");
        // Allow the user to release Ctrl+Enter before dispatch.
        await Task.Delay(140, token);
        if (Expired) throw new InvalidOperationException("Preview expired.");
        window.RequireFront();
        if (editor != null)
        {
            await window.TypeAsync(command.Text, editor, token);
            return "Text sent.";
        }
        if (command.Kind == Operation.Scroll)
        {
            var center = new Point(window.Bounds.X + window.Bounds.Width / 2, window.Bounds.Y + window.Bounds.Height / 2);
            await window.PointAsync(center, command.Text, token);
            return "Scroll sent.";
        }
        var labels = await window.ObserveAsync(command, token);
        var current = First(command, labels);
        if (Expired || initial == null || !initial.Matches(current))
            throw new InvalidOperationException("Target changed. Preview again.");
        if (command.Kind == Operation.Follow) return await FollowAsync(current, progress, token);

        var steps = command.Steps ?? [command.Text];
        for (int i = 0; i < steps.Length; i++)
        {
            string? next = i + 1 < steps.Length ? steps[i + 1] : command.Evidence;
            if (next != null) RequireAbsent(next, labels);
            progress($"Step {i + 1} of {steps.Length}   ·   {current.Name}");
            await window.PointAsync(current.Center, null, token);
            if (next == null) return $"Sent {steps.Length} click{(steps.Length == 1 ? "" : "s")}.";
            progress($"Checking for “{next}”…");
            (current, labels) = await WaitForAsync(next, i == steps.Length - 1, token);
        }
        return $"Verified “{command.Evidence}”.";
    }

    private async Task<(Target, List<Target>)> WaitForAsync(string next, bool final, CancellationToken token)
    {
        var timer = Stopwatch.StartNew();
        Target? candidate = null;
        while (timer.Elapsed < TimeSpan.FromSeconds(4))
        {
            await Task.Delay(50, token);
            var labels = await window.ObserveAsync(command, token);
            if (timer.Elapsed >= TimeSpan.FromSeconds(4)) break;
            Target? fresh;
            try { fresh = Target.Resolve(next, labels); }
            catch (InvalidOperationException) when (final)
            {
                final = false;
                candidate = null;
                continue;
            }
            if (fresh != null && candidate?.Matches(fresh) == true) return (fresh, labels);
            candidate = fresh;
        }
        throw new InvalidOperationException($"Could not verify “{next}”. Check the window.");
    }

    private async Task<string> FollowAsync(Target last, Action<string> progress, CancellationToken token)
    {
        await window.PointAsync(last.Center, null, token);
        var clock = Stopwatch.StartNew();
        var duration = TimeSpan.FromSeconds(command.Seconds);
        int count = 1;
        progress("1 click sent");
        Target? pending = null;
        while (clock.Elapsed < duration)
        {
            await Task.Delay(16, token);
            var labels = await window.ObserveAsync(command, token);
            if (clock.Elapsed >= duration) break;
            var next = Target.Resolve(command.Text, labels);
            if (next == null || Rect.Intersect(last.Box, next.Box) is { Width: > 0, Height: > 0 })
            {
                pending = null;
                continue;
            }
            if (next.Role != initial!.Role || Math.Abs(next.Box.Width - initial.Box.Width) > Math.Max(3, initial.Box.Width * .1) ||
                Math.Abs(next.Box.Height - initial.Box.Height) > Math.Max(3, initial.Box.Height * .1))
                throw new InvalidOperationException("Target changed. Tracking stopped.");
            if (pending?.Matches(next) == true)
            {
                await window.PointAsync(next.Center, null, token);
                last = next;
                pending = null;
                progress($"{++count} clicks sent");
            }
            else pending = next;
        }
        return $"Sent {count} clicks.";
    }
}
