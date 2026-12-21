using Xunit;

namespace BlinkDive.Tests;

public class EarlyIntentTests
{
    [Theory]
    [InlineData("Click Save")]
    [InlineData("Open Notepad")]
    [InlineData("Scroll down")]
    [InlineData("Type hello")]
    [InlineData("Press Enter")]
    [InlineData("打开记事本")]
    [InlineData("點擊儲存")]
    [InlineData("向下滚动")]
    public void CompleteActionsCanStartEarly(string spoken)
    {
        Assert.True(EarlyIntent.TryReady(spoken, out string command));
        Assert.Equal(spoken, command);
    }

    [Theory]
    [InlineData("Click")]
    [InlineData("Open")]
    [InlineData("打开")]
    [InlineData("Click Save and")]
    [InlineData("Open Notepad then")]
    [InlineData("打开记事本然后")]
    [InlineData("hello")]
    [InlineData("what is on my screen?")]
    [InlineData("Ask how to click Save")]
    public void IncompleteOrConversationalSpeechWaits(string spoken)
    {
        Assert.False(EarlyIntent.TryReady(spoken, out _));
    }

    [Theory]
    [InlineData("Stop")]
    [InlineData("Cancel")]
    [InlineData("停止")]
    [InlineData("取消")]
    public void StopIsReadyImmediately(string spoken)
    {
        Assert.True(EarlyIntent.IsStop(spoken));
        Assert.True(EarlyIntent.TryReady(spoken, out _));
    }

    [Fact]
    public void LaterWordsCanExtendAnEarlyCommand()
    {
        Assert.True(EarlyIntent.Extends("Open Notepad and type hello", "Open Notepad"));
        Assert.True(EarlyIntent.SameCommand("Click Save.", "click save"));
        Assert.False(EarlyIntent.SameCommand("Click Save", "Click Print"));
        Assert.False(EarlyIntent.Extends("Open Notepad actually open Calculator", "Open Notepad"));
        Assert.True(EarlyIntent.HasCorrection("Open Notepad actually open Calculator"));
    }

    [Fact]
    public void BrowserShortcutsMatchChineseAndEnglish()
    {
        Assert.True(EarlyIntent.TryBrowserShortcut("然后你帮我打开一个新的标签页", out string sc1, out _));
        Assert.Equal("Press Ctrl+T", sc1);
        Assert.True(EarlyIntent.TryBrowserShortcut("open a new tab", out string sc2, out _));
        Assert.Equal("Press Ctrl+T", sc2);
        Assert.True(EarlyIntent.TryBrowserShortcut("关闭标签页", out string sc3, out _));
        Assert.Equal("Press Ctrl+W", sc3);
        Assert.True(EarlyIntent.TryBrowserShortcut("刷新页面", out string sc4, out _));
        Assert.Equal("Press Ctrl+R", sc4);
    }

    [Fact]
    public void StreamingQueueDispatchesCompletedClausesWhileSpeaking()
    {
        var dispatched = new List<string>();
        var ready = EarlyIntent.ExtractReadyClauses(
            "打开Chrome，然后你帮我打开一个新的标签页，然后打",
            isFinal: false,
            dispatched,
            out string? tail);
        Assert.Equal(2, ready.Count);
        Assert.Equal("打开Chrome", ready[0]);
        Assert.Equal("Press Ctrl+T", ready[1]);
        Assert.Equal("打", tail);

        foreach (string r in ready) dispatched.Add(EarlyIntent.ClauseCoreKey(r));

        // Slight ASR revision of the beginning must NOT re-dispatch already started clauses!
        var readyAgain = EarlyIntent.ExtractReadyClauses(
            "然后你帮我打开Chrome，然后打开一个新的标签页，然后搜索新闻",
            isFinal: true,
            dispatched,
            out _);
        Assert.Single(readyAgain);
        Assert.Contains("搜索新闻", readyAgain[0]);
    }

    [Theory]
    [InlineData("不對，打開 Edge", "打開 Edge")]
    [InlineData("算了，搜索耳機", "搜索耳機")]
    [InlineData("改開 Chrome", "打开 Chrome")]
    [InlineData("改搜 機械鍵盤", "搜索 機械鍵盤")]
    [InlineData("no, wait, open Notepad", "open Notepad")]
    [InlineData("actually search headphones", "search headphones")]
    public void MidFlightCorrectionsExtractReplacement(string spoken, string expected)
    {
        Assert.True(EarlyIntent.TryExtractCorrection(spoken, out string replacement));
        Assert.Equal(expected, replacement);
    }

    [Fact]
    public void ConversationMemoryPreservesTurnsAndPendingQuestion()
    {
        var memory = new ConversationMemory();
        memory.Add("user", "打開 Chrome");
        memory.Add("action", "Opened chrome");
        memory.Add("user", "搜尋耳機");
        memory.Add("assistant", "找到 A 和 B，你要選哪一個？");
        memory.PendingQuestion = new PendingQuestionState("搜尋並選購耳機", "要選 A 還是 B？", ["launch(chrome)"]);

        Assert.Equal(4, memory.Snapshot().Length);
        Assert.Equal("搜尋耳機", memory.LastExchange()?.Question);
        Assert.Equal("找到 A 和 B，你要選哪一個？", memory.LastExchange()?.Answer);
        Assert.NotNull(memory.PendingQuestion);
        Assert.Contains("打開 Chrome", memory.FormatSummary());
    }
}
