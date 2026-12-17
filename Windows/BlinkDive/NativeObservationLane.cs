namespace BlinkDive;

/// <summary>
/// Bounds UI Automation work even when cancellation cannot interrupt a
/// third-party COM provider. A timed-out caller never frees the worker slot.
/// </summary>
internal sealed class NativeObservationLane(int maxWorkers = 2)
{
    private readonly object sync = new();
    private readonly HashSet<uint> active = [];
    private TaskCompletionSource changed = NewSignal();

    private static TaskCompletionSource NewSignal() =>
        new(TaskCreationOptions.RunContinuationsAsynchronously);

    internal async Task<T> ReadAsync<T>(uint process, Func<CancellationToken, T> read,
        TimeSpan timeout, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(token);
        budget.CancelAfter(timeout);
        var readToken = budget.Token;
        try
        {
            while (true)
            {
                readToken.ThrowIfCancellationRequested();
                Task wake;
                lock (sync)
                {
                    if (active.Count < maxWorkers && active.Add(process)) break;
                    wake = changed.Task;
                }
                await wake.WaitAsync(readToken).ConfigureAwait(false);
            }

            // Do not pass the token to Task.Run. The delegate must execute its
            // finally even when cancellation wins before the worker is scheduled.
            var worker = Task.Run(() =>
            {
                try
                {
                    readToken.ThrowIfCancellationRequested();
                    var value = read(readToken);
                    readToken.ThrowIfCancellationRequested();
                    return value;
                }
                finally
                {
                    TaskCompletionSource signal;
                    lock (sync)
                    {
                        active.Remove(process);
                        signal = changed;
                        changed = NewSignal();
                    }
                    signal.TrySetResult();
                }
            });
            // A late COM failure after the caller has stopped must be observed.
            _ = worker.ContinueWith(static t => { _ = t.Exception; }, CancellationToken.None,
                TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
                TaskScheduler.Default);
            var result = await worker.WaitAsync(readToken).ConfigureAwait(false);
            readToken.ThrowIfCancellationRequested();
            return result;
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested && readToken.IsCancellationRequested)
        {
            throw new TimeoutException("Windows is still reading the app. Try again once it responds.");
        }
    }
}
