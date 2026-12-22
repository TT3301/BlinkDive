using Xunit;

namespace BlinkDive.Tests;

public class InstaBoxFleetTests
{
    [Fact]
    public void ParsesAMachineListAndASingleObject()
    {
        const string list = """
            {"machines":[{"id":"m_1","name":"gpu-box","state":"running","gpu":"L4","spec":{"vcpus":4}}]}
            """;
        var machines = InstaBoxFleet.ParseMachines(list);
        Assert.Single(machines);
        Assert.Equal("gpu-box", machines[0].DisplayName);
        Assert.True(machines[0].IsRunning);
        Assert.Contains("L4", machines[0].Detail);

        var one = InstaBoxFleet.ParseMachines("""{"id":"m_2","name":"idle","state":"stopped"}""");
        Assert.False(one[0].IsRunning);

        var live = InstaBoxFleet.ParseMachines("""
            [{"id":"m_3","name":"fast-island-6752","state":"running","vcpus":11,"template":{"id":"gpu"},"spec":{"vcpus":11,"gpuType":"l4"}}]
            """);
        Assert.Equal("l4", live[0].Gpu);
        Assert.Contains("l4", live[0].Detail);
        Assert.Contains("11 vCPU", live[0].Detail);
    }

    [Fact]
    public void CreateUsesGpuForRtxAndTemplateOtherwise()
    {
        Assert.Contains("--gpu", InstaBoxFleet.CreateArguments("blinkdive-gpu", "rtx5090"));
        Assert.Contains("t4", InstaBoxFleet.CreateArguments("box", "t4"));
        Assert.DoesNotContain("--template", InstaBoxFleet.CreateArguments("box", "t4"));
        Assert.Equal("job_1", InstaBoxFleet.JobId("""{"jobId":"job_1"}"""));
        Assert.Throws<InvalidOperationException>(() => InstaBoxFleet.CreateArguments("bad name", "l4"));
    }

    [Fact]
    public void ReadsGpuIdsFromThePricingPage()
    {
        var gpus = InstaBoxFleet.ParseGpuTypes("NVIDIA L4 (<code>l4</code>) and NVIDIA GeForce RTX 5090 (<code>rtx5090</code>)");
        Assert.Contains(gpus, gpu => gpu.Id == "l4");
        Assert.Contains(gpus, gpu => gpu.Id == "rtx5090");
    }

    [Fact]
    public void FindsTheProcessListeningOnTheTunnelPort()
    {
        const string netstat = """
              TCP    127.0.0.1:8000         0.0.0.0:0              LISTENING       32560
              TCP    127.0.0.1:18000        0.0.0.0:0              LISTENING       11
              TCP    [::1]:8000             [::]:0                 LISTENING       32560
            """;
        var pids = InstaBoxTunnel.ParseListeningPids(netstat, 8000);
        Assert.Equal([32560], pids);
        Assert.True(InstaBoxTunnel.LooksLikeBlinkDiveTunnel("ssh.exe", "ssh -L 8000:127.0.0.1:8000", 8000));
        Assert.False(InstaBoxTunnel.LooksLikeBlinkDiveTunnel("chrome.exe", "chrome.exe", 8000));
    }
}
