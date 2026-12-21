using System.Text.Json;

namespace BlinkDive;

internal sealed record InstaBoxModelPreset(
    string Tier,
    string Vlm,
    string Asr,
    double RequiredVramGb,
    double DiskGb,
    string VramLabel,
    string LatencyOn5090);

internal enum ModelFit { Optimal, Tight, Unsupported }

internal sealed record ModelEvaluation(InstaBoxModelPreset Preset, ModelFit Fit, string EstimatedLatency, string Note);

internal sealed record MachineSpecs(
    string Name,
    string State,
    int GpuCount,
    string GpuType,
    double EstimatedVramGb,
    int Vcpus,
    double RamGb,
    double DiskGb);

internal sealed record MachineEvaluation(
    MachineSpecs Specs,
    bool CanRunAnyModel,
    string RecommendedTier,
    string Headline,
    string Detail,
    IReadOnlyList<ModelEvaluation> Models);

/// <summary>
/// Evaluates an InstaBox machine's hardware specs against BlinkDive's remote GPU model presets
/// and reports honest VRAM fit, download size, estimated latency, or an explicit unusable verdict.
/// </summary>
internal static class InstaBoxEvaluator
{
    internal static readonly InstaBoxModelPreset[] Presets =
    [
        new("laya", "", "Qwen/Qwen3-ASR-1.7B", 8, 5, "~6 GB (Laya + ASR)", "~20–60 ms/decision"),
        new("laya-only", "", "", 4, 2, "~2 GB (Laya only)", "~20–45 ms/decision"),
        new("qwen3-vl-8b-fp8", "Qwen/Qwen3-VL-8B-Instruct-FP8", "Qwen/Qwen3-ASR-1.7B", 16, 12, "~14 GB (VLM + ASR)", "~120–320 ms/step"),
        new("qwen3-vl-4b", "Qwen/Qwen3-VL-4B-Instruct", "Qwen/Qwen3-ASR-1.7B", 11, 10, "~9 GB (VLM + ASR)", "~80–200 ms/step"),
        new("qwen3-vl-32b-awq", "Qwen/Qwen3-VL-32B-Instruct-AWQ", "Qwen/Qwen3-ASR-1.7B", 28, 22, "~26 GB (VLM + ASR)", "~380–820 ms/step"),
        new("asr-only", "", "Qwen/Qwen3-ASR-1.7B", 6, 3.5, "~4 GB (ASR only)", "~40–110 ms/utterance"),
    ];

    internal static double EstimateVramPerGpuGb(string gpuType)
    {
        string g = (gpuType ?? "").ToLowerInvariant();
        if (g.Contains("h200")) return 141;
        if (g.Contains("b200")) return 192;
        if (g.Contains("h100")) return 80;
        if (g.Contains("a100") && g.Contains("80")) return 80;
        if (g.Contains("a100")) return 40;
        if (g.Contains("l40")) return 48;
        if (g.Contains("a6000") || g.Contains("6000")) return 48;
        if (g.Contains("5090")) return 32;
        if (g.Contains("4090") || g.Contains("3090")) return 24;
        if (g.Contains("l4") || g.Contains("a10")) return 24;
        if (g.Contains("t4") || g.Contains("4080") || g.Contains("5080")) return 16;
        if (g.Contains("4070") || g.Contains("3080")) return 12;
        if (g.Contains("3060")) return 12;
        return g.Length > 0 ? 16 : 0;
    }

    private static double LatencyScale(string gpuType)
    {
        string g = (gpuType ?? "").ToLowerInvariant();
        if (g.Contains("b200")) return 0.55;
        if (g.Contains("h200") || g.Contains("h100")) return 0.7;
        if (g.Contains("5090")) return 1.0;
        if (g.Contains("4090") || g.Contains("l40")) return 1.3;
        if (g.Contains("a100")) return 1.25;
        if (g.Contains("3090") || g.Contains("a10") || g.Contains("l4")) return 2.1;
        if (g.Contains("t4")) return 3.4;
        return 1.8;
    }

    private static string ScaleLatencyLabel(string base5090, double factor)
    {
        if (Math.Abs(factor - 1.0) < 0.05) return base5090;
        var nums = System.Text.RegularExpressions.Regex.Matches(base5090, @"\d+")
            .Select(m => int.Parse(m.Value)).ToArray();
        if (nums.Length >= 2)
        {
            int lo = Math.Max(20, (int)Math.Round(nums[0] * factor / 10.0) * 10);
            int hi = Math.Max(lo + 20, (int)Math.Round(nums[1] * factor / 10.0) * 10);
            string unit = base5090.Contains("utterance") ? "ms/utterance" : "ms/step";
            return $"~{lo}–{hi} {unit}";
        }
        return base5090;
    }

    internal static MachineSpecs? ParseMachineJson(string json, double? liveVramGb = null, string? liveGpuName = null)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            string name = root.TryGetProperty("name", out var n) ? n.GetString() ?? "" : "";
            string state = root.TryGetProperty("state", out var st) ? st.GetString() ?? "unknown" : "unknown";
            int vcpus = root.TryGetProperty("vcpus", out var vc) && vc.TryGetInt32(out int vi) ? vi : 0;
            double ramGb = root.TryGetProperty("memMiB", out var mm) && mm.TryGetDouble(out double mmd) ? Math.Round(mmd / 1024.0, 1) : 0;
            double diskGb = 0;
            int gpuCount = 0;
            string gpuType = liveGpuName ?? "";

            if (root.TryGetProperty("spec", out var spec) && spec.ValueKind == JsonValueKind.Object)
            {
                if (vcpus == 0 && spec.TryGetProperty("vcpus", out var svc) && svc.TryGetInt32(out int svi)) vcpus = svi;
                if (ramGb == 0 && spec.TryGetProperty("memMiB", out var smm) && smm.TryGetDouble(out double smmd)) ramGb = Math.Round(smmd / 1024.0, 1);
                if (spec.TryGetProperty("persistentDiskGiB", out var pd) && pd.TryGetDouble(out double pdd)) diskGb = pdd;
                if (spec.TryGetProperty("gpus", out var g) && g.TryGetInt32(out int gi)) gpuCount = gi;
                if (string.IsNullOrWhiteSpace(gpuType) && spec.TryGetProperty("gpuType", out var gt) && gt.ValueKind == JsonValueKind.String)
                    gpuType = gt.GetString() ?? "";
            }
            if (root.TryGetProperty("storage", out var storage) && storage.ValueKind == JsonValueKind.Object)
            {
                if (diskGb == 0 && storage.TryGetProperty("sizeGiB", out var sd) && sd.TryGetDouble(out double sdd)) diskGb = sdd;
            }

            if (liveVramGb is > 0 && gpuCount == 0) gpuCount = 1;
            double totalVram = liveVramGb is > 0
                ? Math.Round(liveVramGb.Value, 1)
                : Math.Round(EstimateVramPerGpuGb(gpuType) * Math.Max(0, gpuCount), 1);

            return new MachineSpecs(name, state, gpuCount, gpuType, totalVram, vcpus, ramGb, diskGb);
        }
        catch (Exception)
        {
            return null;
        }
    }

    internal static MachineEvaluation Evaluate(MachineSpecs specs)
    {
        double factor = LatencyScale(specs.GpuType);
        var modelEvals = new List<ModelEvaluation>(Presets.Length);

        if (specs.GpuCount <= 0 || specs.EstimatedVramGb < 6)
        {
            foreach (var p in Presets)
                modelEvals.Add(new ModelEvaluation(p, ModelFit.Unsupported, "N/A", "No compatible GPU / < 6 GB VRAM"));
            string why = specs.GpuCount <= 0
                ? "No GPU detected (CPU-only machine)"
                : $"Insufficient VRAM (~{specs.EstimatedVramGb:0.0} GB; requires at least 6 GB)";
            return new MachineEvaluation(
                specs,
                CanRunAnyModel: false,
                RecommendedTier: "none",
                Headline: "Unavailable · This machine cannot run BlinkDive GPU models",
                Detail: $"{why} · {specs.Vcpus} vCPU / {specs.RamGb:0.#} GB RAM. Switch to a GPU sandbox (recommended: 24–32 GB VRAM).",
                Models: modelEvals);
        }

        string recommended = "none";
        bool anySupported = false;

        foreach (var p in Presets)
        {
            bool diskOk = specs.DiskGb <= 0 || specs.DiskGb >= p.DiskGb + 4;
            string estLat = ScaleLatencyLabel(p.LatencyOn5090, factor);
            if (!diskOk)
            {
                modelEvals.Add(new ModelEvaluation(p, ModelFit.Unsupported, "N/A", $"Disk too small ({specs.DiskGb:0.#} GB < {p.DiskGb + 4:0.#} GB)"));
                continue;
            }
            if (specs.EstimatedVramGb >= p.RequiredVramGb + 2)
            {
                anySupported = true;
                modelEvals.Add(new ModelEvaluation(p, ModelFit.Optimal, estLat, $"Optimal · {estLat}"));
            }
            else if (specs.EstimatedVramGb >= p.RequiredVramGb - 2)
            {
                anySupported = true;
                modelEvals.Add(new ModelEvaluation(p, ModelFit.Tight, estLat, $"Tight VRAM · {estLat}"));
            }
            else
            {
                modelEvals.Add(new ModelEvaluation(p, ModelFit.Unsupported, "N/A", $"Needs ~{p.RequiredVramGb:0} GB VRAM"));
            }
        }

        if (!anySupported)
        {
            return new MachineEvaluation(
                specs,
                CanRunAnyModel: false,
                RecommendedTier: "none",
                Headline: "Unavailable · Insufficient VRAM or disk space",
                Detail: $"{specs.GpuType} ({specs.EstimatedVramGb:0.0} GB VRAM, {specs.DiskGb:0.#} GB /data) cannot load any BlinkDive model preset.",
                Models: modelEvals);
        }

        // Prefer balanced qwen3-vl-8b-fp8 when optimal, else largest fitting VLM, else asr-only.
        if (modelEvals.Any(m => m.Preset.Tier == "qwen3-vl-8b-fp8" && m.Fit == ModelFit.Optimal))
            recommended = "qwen3-vl-8b-fp8";
        else if (modelEvals.Any(m => m.Preset.Tier == "qwen3-vl-32b-awq" && m.Fit != ModelFit.Unsupported))
            recommended = "qwen3-vl-32b-awq";
        else if (modelEvals.Any(m => m.Preset.Tier == "qwen3-vl-4b" && m.Fit != ModelFit.Unsupported))
            recommended = "qwen3-vl-4b";
        else
            recommended = "asr-only";

        var recEval = modelEvals.First(m => m.Preset.Tier == recommended);
        string supportedList = string.Join(", ", modelEvals.Where(m => m.Fit != ModelFit.Unsupported).Select(m => m.Preset.Tier));
        string gpuLabel = string.IsNullOrWhiteSpace(specs.GpuType) ? $"{specs.GpuCount}× GPU" : $"{specs.GpuCount}× {specs.GpuType}";
        return new MachineEvaluation(
            specs,
            CanRunAnyModel: true,
            RecommendedTier: recommended,
            Headline: $"✓ Compatible · {gpuLabel} ({specs.EstimatedVramGb:0.0} GB VRAM) · Recommended: {recommended}",
            Detail: $"{specs.Vcpus} vCPU · {specs.RamGb:0.#} GB RAM · {specs.DiskGb:0.#} GB /data · Est. speed: {recEval.EstimatedLatency} · Can run: {supportedList}",
            Models: modelEvals);
    }
}
