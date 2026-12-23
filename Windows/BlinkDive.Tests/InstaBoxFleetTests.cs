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
    public void BusyPortFallsBackWithoutDisturbingExistingListener()
    {
        using var existing = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        existing.Start();
        int remote = ((System.Net.IPEndPoint)existing.LocalEndpoint).Port;
        int local = InstaBoxTunnel.SelectLocalPort(remote);
        Assert.NotEqual(remote, local);
        Assert.InRange(local, 1, 65535);
        Assert.True(existing.Server.IsBound);
        existing.Stop();
        Assert.Equal(remote, InstaBoxTunnel.SelectLocalPort(remote));
    }
}
