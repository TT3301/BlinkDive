using System;
using System.Collections.Generic;
using System.Text;
using System.Text.Json;

namespace BlinkDive;

internal enum GeminiLiveDecision { Ignore, Partial, Final, Hold, Freeze, Duplicate }

internal sealed class GeminiLiveTurn
{
    internal string Transcript = "";
    readonly HashSet<string> tools = new();

    internal GeminiLiveDecision Receive(GeminiMessage message)
    {
        switch (message.Type)
        {
            case GeminiMessageKind.Input:
                Transcript = message.Text;
                return message.Text.Length == 0 ? GeminiLiveDecision.Ignore : GeminiLiveDecision.Partial;
            case GeminiMessageKind.Turn:
                return Transcript.Length == 0 ? GeminiLiveDecision.Ignore : GeminiLiveDecision.Final;
            case GeminiMessageKind.Interrupted:
                return GeminiLiveDecision.Hold;
            case GeminiMessageKind.GoAway:
                return GeminiLiveDecision.Freeze;
            case GeminiMessageKind.Tool:
                return tools.Add(message.Id) ? GeminiLiveDecision.Ignore : GeminiLiveDecision.Duplicate;
            default:
                return GeminiLiveDecision.Ignore;
        }
    }
}

internal enum GeminiMessageKind { Setup, Input, Output, Audio, Interrupted, Turn, GoAway, Tool }

internal readonly record struct GeminiMessage(GeminiMessageKind Type, string Text = "", string Id = "", string Name = "");

internal static class GeminiLive
{
    internal const string Model = "models/gemini-4-live";

    internal static string Setup() =>
        "{\"setup\":{\"model\":\"models/gemini-4-live\",\"generationConfig\":{\"responseModalities\":[\"AUDIO\"]},\"inputAudioTranscription\":{},\"outputAudioTranscription\":{}}}";

    internal static string AudioFrame(byte[] pcm) =>
        "{\"realtimeInput\":{\"audio\":{\"mimeType\":\"audio/pcm;rate=16000\",\"data\":\"" +
        Convert.ToBase64String(pcm) + "\"}}}";

    internal static List<GeminiMessage> Decode(string json)
    {
        var messages = new List<GeminiMessage>();
        JsonDocument document;
        try { document = JsonDocument.Parse(json); }
        catch (JsonException) { return messages; }
        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return messages;
            if (root.TryGetProperty("setupComplete", out _)) messages.Add(new(GeminiMessageKind.Setup));
            if (root.TryGetProperty("goAway", out _)) messages.Add(new(GeminiMessageKind.GoAway));
            if (root.TryGetProperty("toolCall", out var tool) &&
                tool.TryGetProperty("functionCalls", out var calls))
            {
                foreach (var call in calls.EnumerateArray())
                {
                    if (call.TryGetProperty("id", out var id) && id.GetString() is string toolId &&
                        call.TryGetProperty("name", out var name) && name.GetString() is string toolName)
                        messages.Add(new(GeminiMessageKind.Tool, Id: toolId, Name: toolName));
                }
            }
            if (!root.TryGetProperty("serverContent", out var content)) return messages;
            if (content.TryGetProperty("inputTranscription", out var input) &&
                input.TryGetProperty("text", out var inputText) && inputText.GetString() is string heard)
                messages.Add(new(GeminiMessageKind.Input, heard));
            if (content.TryGetProperty("outputTranscription", out var output) &&
                output.TryGetProperty("text", out var outputText) && outputText.GetString() is string spoken)
                messages.Add(new(GeminiMessageKind.Output, spoken));
            if (content.TryGetProperty("modelTurn", out var turn) &&
                turn.TryGetProperty("parts", out var parts))
            {
                foreach (var part in parts.EnumerateArray())
                {
                    if (part.TryGetProperty("inlineData", out _)) messages.Add(new(GeminiMessageKind.Audio));
                    if (part.TryGetProperty("text", out var text) && text.GetString() is string partText && partText.Length > 0)
                        messages.Add(new(GeminiMessageKind.Output, partText));
                }
            }
            if (content.TryGetProperty("interrupted", out var interrupted) && interrupted.ValueKind == JsonValueKind.True)
                messages.Add(new(GeminiMessageKind.Interrupted));
            if (content.TryGetProperty("turnComplete", out var complete) && complete.ValueKind == JsonValueKind.True)
                messages.Add(new(GeminiMessageKind.Turn));
        }
        return messages;
    }

    internal static List<GeminiMessage> Decode(byte[] data) => Decode(Encoding.UTF8.GetString(data));
}
