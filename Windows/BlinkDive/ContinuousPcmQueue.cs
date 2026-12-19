namespace BlinkDive;

/// <summary>Owned by the capture lock. An incomplete utterance is never a valid transcript.</summary>
internal sealed class ContinuousPcmQueue(int capacity)
{
    private readonly Queue<byte[]> chunks = new();
    internal bool Failed { get; private set; }

    internal bool Push(byte[] pcm)
    {
        if (Failed) return false;
        if (pcm.Length == 0 || pcm.Length % 2 != 0 || chunks.Count >= capacity)
        {
            Failed = true;
            chunks.Clear();
            return false;
        }
        chunks.Enqueue(pcm);
        return true;
    }

    internal bool TryTake(out byte[]? pcm) => chunks.TryDequeue(out pcm);
    internal void Clear() => chunks.Clear();
}
