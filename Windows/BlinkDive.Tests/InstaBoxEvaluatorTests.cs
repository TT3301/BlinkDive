using Xunit;

namespace BlinkDive.Tests;

public class InstaBoxEvaluatorTests
{
    [Fact]
    public void Rtx5090FitsBalancedAndHighQualityModels()
    {
        const string json = """
        {
          "name": "example-gpu-box-0001",
          "state": "running",
          "vcpus": 28,
          "memMiB": 49152,
          "spec": { "vcpus": 28, "memMiB": 49152, "persistentDiskGiB": 500, "gpus": 1, "gpuType": "rtx5090" }
        }
        """;
        var specs = InstaBoxEvaluator.ParseMachineJson(json);
        Assert.NotNull(specs);
        var eval = InstaBoxEvaluator.Evaluate(specs!);
        Assert.True(eval.CanRunAnyModel);
        Assert.Equal("qwen3-vl-8b-fp8", eval.RecommendedTier);
        Assert.Contains(eval.Models, m => m.Preset.Tier == "qwen3-vl-32b-awq" && m.Fit != ModelFit.Unsupported);
    }

    [Fact]
    public void CpuOnlySandboxIsMarkedUnusable()
    {
        const string json = """
        {
          "name": "tiny-cpu-box",
          "state": "running",
          "vcpus": 4,
          "memMiB": 8192,
          "spec": { "vcpus": 4, "memMiB": 8192, "persistentDiskGiB": 20 }
        }
        """;
        var specs = InstaBoxEvaluator.ParseMachineJson(json);
        Assert.NotNull(specs);
        var eval = InstaBoxEvaluator.Evaluate(specs!);
        Assert.False(eval.CanRunAnyModel);
        Assert.Equal("none", eval.RecommendedTier);
        Assert.Contains("cannot run BlinkDive GPU models", eval.Headline);
    }

    [Fact]
    public void SmallDiskMarksLargeModelUnsupported()
    {
        var specs = new MachineSpecs("small-disk-5090", "running", 1, "rtx5090", 32, 16, 32, 16);
        var eval = InstaBoxEvaluator.Evaluate(specs);
        Assert.True(eval.CanRunAnyModel);
        Assert.Contains(eval.Models, m => m.Preset.Tier == "qwen3-vl-32b-awq" && m.Fit == ModelFit.Unsupported);
    }

    [Fact]
    public void PairingCodeFollowsUnambiguousFourByFourFormat()
    {
        for (int i = 0; i < 20; i++)
        {
            string code = Bar.GeneratePairingCode();
            Assert.Equal(9, code.Length);
            Assert.Equal('-', code[4]);
            Assert.DoesNotContain('0', code);
            Assert.DoesNotContain('O', code);
            Assert.DoesNotContain('1', code);
            Assert.DoesNotContain('I', code);
        }
    }
}
