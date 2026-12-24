using Xunit;
namespace BlinkDive.Tests;
public sealed class ResetDataScopeTests
{
    [Fact] public void ResetRemovesOnlyKnownAppData()
    {
        string root=Path.Combine(Path.GetTempPath(),"bd-reset-"+Guid.NewGuid());
        Directory.CreateDirectory(root);string app=Path.Combine(root,"BlinkDive");Directory.CreateDirectory(app);
        try {
            Directory.CreateDirectory(Path.Combine(app,"models"));File.WriteAllText(Path.Combine(app,"models","small.bin"),"fixture");
            File.WriteAllText(Path.Combine(app,"experience-v1.json"),"fixture");File.WriteAllText(Path.Combine(app,"BlinkDive.exe"),"binary");
            File.WriteAllText(Path.Combine(root,"unrelated.txt"),"private");
            ResetDataScope.Clear(app);
            Assert.False(Directory.Exists(Path.Combine(app,"models")));
            Assert.False(File.Exists(Path.Combine(app,"experience-v1.json")));
            Assert.True(File.Exists(Path.Combine(app,"BlinkDive.exe")));
            Assert.Equal("private",File.ReadAllText(Path.Combine(root,"unrelated.txt")));
        } finally {Directory.Delete(root,true);}
    }
    [Fact] public void LinkedDataDoesNotDeleteExternalTarget()
    {
        if(OperatingSystem.IsWindows())return; // native Windows symlink privilege is optional; Linux checks traversal semantics
        string root=Path.Combine(Path.GetTempPath(),"bd-reset-link-"+Guid.NewGuid());
        string app=Path.Combine(root,"BlinkDive"), other=Path.Combine(root,"Other");
        Directory.CreateDirectory(app);Directory.CreateDirectory(other);
        try {
            File.WriteAllText(Path.Combine(other,"preserve.txt"),"outside");
            Directory.CreateSymbolicLink(Path.Combine(app,"models"),other);
            ResetDataScope.Clear(app);
            Assert.Equal("outside",File.ReadAllText(Path.Combine(other,"preserve.txt")));
            Assert.False(Directory.Exists(Path.Combine(app,"models")));
        } finally {Directory.Delete(root,true);}
    }
}
