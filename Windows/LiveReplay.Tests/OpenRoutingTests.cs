using BlinkDive;
using Xunit;

public sealed class OpenRoutingTests
{
    private static bool Installed(string name) => new[]{"Chrome","Notepad","YouTube","Settings","Calculator"}.Contains(name,StringComparer.OrdinalIgnoreCase);
    [Theory]
    [InlineData("Open YouTube","YouTube")]
    [InlineData("打开 YouTube","YouTube")]
    [InlineData("Visit GitHub","GitHub")]
    [InlineData("Open youtube.com/watch?v=example","YouTube")]
    public void WebsiteAliasDoesNotLaunchEvenWithInstalledPwa(string raw,string display)
    {
        var request=OpenRouting.Parse(raw);
        Assert.NotNull(request);
        var decision=OpenRouting.Resolve(request!,true,true,[],Installed);
        Assert.Equal(OpenRoute.Website,decision.Route);
        Assert.Equal(display,decision.Site!.DisplayName);
    }
    [Theory]
    [InlineData("Launch YouTube")]
    [InlineData("Open the YouTube app")]
    [InlineData("Open app YouTube")]
    public void ExplicitAppIdentityIsNotReinterpretedAsWebsite(string raw)
    {
        var request=OpenRouting.Parse(raw);
        Assert.Equal(OpenKind.Application,request!.Kind);
        Assert.Equal(OpenRoute.Application,OpenRouting.Resolve(request,true,true,[],Installed).Route);
        Assert.Equal(OpenRoute.Clarify,OpenRouting.Resolve(request,true,true,[],_=>false).Route);
    }
    [Theory]
    [InlineData("Open Settings","Settings")]
    [InlineData("Open Project Report","Project Report")]
    [InlineData("打开 下载","下载")]
    [InlineData("Open YouTube link","YouTube")]
    public void VisibleTargetWinsOverInstalledApp(string raw,string label)
    {
        var request=OpenRouting.Parse(raw)!;
        Assert.Equal(OpenRoute.Control,OpenRouting.Resolve(request,true,true,[label],Installed).Route);
        Assert.Equal(OpenRoute.Clarify,OpenRouting.Resolve(request,true,true,[label,label],Installed).Route);
    }
    [Fact]
    public void NoGuessWhenBrowserLocalTargetIsAbsent()
    {
        Assert.Equal(OpenRoute.Clarify,OpenRouting.Resolve(OpenRouting.Parse("Open Settings")!,true,true,[],Installed).Route);
        Assert.Equal(OpenRoute.Application,OpenRouting.Resolve(OpenRouting.Parse("Launch Settings")!,true,true,[],Installed).Route);
        Assert.Equal(OpenRoute.Clarify,OpenRouting.Resolve(OpenRouting.Parse("Open YuTube")!,true,true,[],Installed,_=>"Chrome",true).Route);
        Assert.Equal(OpenRoute.Clarify,OpenRouting.Resolve(OpenRouting.Parse("Visit Unseen Website")!,true,true,[],_=>false).Route);
        Assert.Equal(OpenRoute.Application,OpenRouting.Resolve(OpenRouting.Parse("Open Notepad")!,true,true,[],Installed).Route);
    }
    [Theory]
    [InlineData("https://www.youtube.com/","youtube.com",true)]
    [InlineData("https://example.com/a?x=2","example.com/a?x=2",true)]
    [InlineData("https://example.com/a","example.com/b",false)]
    [InlineData("https://example.com/","example.com.evil.test",false)]
    [InlineData("https://example.com/","https://user:password@example.com/",false)]
    [InlineData("https://example.com/","chrome-error://chromewebdata/",false)]
    [InlineData("https://example.com/","http://example.com/",false)]
    public void DestinationVerifiedAgainstAddressNotWindowTitle(string expected,string observed,bool ok)=>
        Assert.Equal(ok,BrowserNavigationReceipt.Matches(expected,observed));
    [Fact]
    public void CompoundOpenTargetsAreResolvedAtExecutionTime()
    {
        var steps = TargetClassifier.TryDecompose("Open Settings then open YouTube", Installed);
        Assert.NotNull(steps);
        Assert.Equal(CompoundStepKind.OpenTarget,steps![0].Kind);
        Assert.Equal("Open Settings",steps[0].Value);
        Assert.Equal(CompoundStepKind.OpenWebsite,steps[1].Kind);
    }

    [Fact]
    public void ExplicitWebsiteAndApplicationGrammarStayDistinct()
    {
        Assert.Equal(Operation.Open,Command.Parse("Open YouTube").Kind);
        Assert.Equal(Operation.Launch,Command.Parse("Open the YouTube app").Kind);
        Assert.Equal(Operation.Click,Command.Parse("Open YouTube link").Kind);
        Assert.False(BrowserNavigationReceipt.Matches("https://youtube.com/","youtube.com/watch?v=x",false));
    }

    [Fact]
    public void BrowserBrandAndIncidentalTitleDoNotIdentifySite()
    {
        Assert.Null(TargetClassifier.InferSiteFromTitle("Example Domain - Google Chrome"));
        Assert.Null(TargetClassifier.InferSiteFromTitle("Example Domain - Microsoft Edge"));
        Assert.Equal("youtube",TargetClassifier.InferSiteFromTitle("Some video - YouTube - Google Chrome")?.Key);
        var ctx = new SessionContext();
        var actual=ctx.ResolveContextualAction("Search release","chrome","YouTube - Google Chrome",frontAddress:"https://github.com/");
        Assert.Equal("github",actual?.Site?.Key);
        Assert.Equal("https://example.com/path!,",OpenRouting.Parse("open https://example.com/path!,")?.Target);
    }

    [Fact]
    public void StaleSiteIsNotUsedForNewTabOrNonbrowser()
    {
        var ctx=new SessionContext();
        ctx.RecordOpenSite("youtube","chrome");
        var action=ctx.ResolveContextualAction("Search weather","chrome","New Tab - Google Chrome");
        Assert.Equal("google",action!.Site!.Key);
        Assert.Null(ctx.ResolveContextualAction("Open the first video","notepad","Notes"));
        Assert.Null(ctx.ResolveContextualAction("Search this one","chrome","New Tab - Google Chrome"));
    }
}
