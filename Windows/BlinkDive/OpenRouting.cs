using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal enum OpenKind { Automatic, Website, Application, Visible }
internal enum OpenRoute { Website, Application, Control, Clarify }
internal sealed record OpenRequest(OpenKind Kind, string Target);
internal sealed record OpenDecision(OpenRoute Route, string Target, SiteTarget? Site = null, string? Reason = null);

// "Open" is an intention, not an application-launch primitive. The caller
// supplies fresh actionable labels from the window captured at submission.
internal static class OpenRouting
{
    private const RegexOptions O=RegexOptions.IgnoreCase|RegexOptions.CultureInvariant;
    internal static OpenRequest? Parse(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)||Command.RequiresAtomicRouting(raw))return null;
        // Explicit URL text is literal, including punctuation in its path/query.
        var directUrl = Regex.Match(raw.Trim(),@"^(?:please\s+)?(?:open|visit|go to|navigate to)\s+(https?://\S+)$",O);
        if (directUrl.Success && Command.NormalizeUrl(directUrl.Groups[1].Value) is { } literalUrl)
            return new(OpenKind.Website,literalUrl);
        string text=TargetClassifier.StripSpokenFillers(raw);
        if (Regex.IsMatch(text,@"\b(?:and then|then|verify)\b|然后|然後|接着|接著|[，,;；]",O))return null;
        var m=Regex.Match(text,
            @"^(?<verb>open|launch|start|run|switch\s+to|visit|go\s+to|navigate\s+to|browse\s+to|load|打开|打開|开启|開啟|启动|啟動|访问|訪問|浏览|瀏覽|切换到|切換到|进入|進入)(?:\s+|(?<=[\u4e00-\u9fff]))(?<name>.+)$",O);
        if(!m.Success)return null;
        string verb=m.Groups["verb"].Value.ToLowerInvariant();
        string name=m.Groups["name"].Value.Trim();
        // Named-browser compositions and result ordinals have their own
        // ordered, live-window-aware route; do not collapse them into an app.
        if(Regex.IsMatch(name,@"\s+(?:in|with|using)\s+\S|^(?:the\s+)?(?:first|second|third|this|that|one)(?:\s|$)|^(?:it|视频|視頻|影片)$|^(?:第[一二三123]|这个|這個|由)|\b(?:video|clip|result)\s*$|(?:视频|視頻|影片)$",O))return null;
        var kind=verb is "launch" or "start" or "run" or "启动" or "啟動" ? OpenKind.Application :
            verb is "visit" or "navigate to" or "browse to" or "访问" or "訪問" or "浏览" or "瀏覽" ? OpenKind.Website : OpenKind.Automatic;
        if(Regex.IsMatch(name,@"^(?:the\s+)?(?:app|application)\s+|(?:\s+(?:app|application)|应用|應用|软件|軟體)$",O))
        {
            kind=OpenKind.Application;
            name=Regex.Replace(name,@"^(?:the\s+)?(?:app|application)\s+|(?:\s+(?:app|application)|应用|應用|软件|軟體)$","",O);
        }
        else if(Regex.IsMatch(name,@"^(?:the\s+)?(?:website|webpage|site)\s+|(?:\s+(?:website|webpage|site)|网站|網站|网页|網頁)$",O))
        {
            kind=OpenKind.Website;
            name=Regex.Replace(name,@"^(?:the\s+)?(?:website|webpage|site)\s+|(?:\s+(?:website|webpage|site)|网站|網站|网页|網頁)$","",O);
        }
        else if(Regex.IsMatch(name,@"^(?:the\s+)?(?:button|link|menu|control)\s+|\s+(?:button|link|menu|control)$|(?:按钮|按鈕|链接|連結|菜单|選單)$",O))
        {
            kind=OpenKind.Visible;
            name=Regex.Replace(name,@"^(?:the\s+)?(?:button|link|menu|control)\s+|\s+(?:button|link|menu|control)$|(?:按钮|按鈕|链接|連結|菜单|選單)$","",O);
        }
        name=Regex.Replace(name.Trim(),@"^(?:the\s+)","",O).Trim();
        return name.Length is >0 and <=2048?new(kind,name):null;
    }

    internal static OpenDecision Resolve(OpenRequest request,bool browser,bool windowAvailable,
        IReadOnlyList<string> visibleLabels,Func<string,bool> exactApplication,
        Func<string,string?>? fuzzyApplication=null,bool allowFuzzy=false)
    {
        string name=request.Target;
        if(request.Kind==OpenKind.Application)
        {
            if(exactApplication(name))return new(OpenRoute.Application,name);
            if(allowFuzzy&&fuzzyApplication?.Invoke(name) is { } fuzzy)return new(OpenRoute.Clarify,name,Reason:$"Did you mean the installed app “{fuzzy}”? Say launch {fuzzy} to confirm.");
            return new(OpenRoute.Clarify,name,Reason:$"No installed app exactly matches “{name}”. If you mean a website, say visit or provide its address.");
        }
        SiteTarget? site=request.Kind==OpenKind.Visible?null:TargetClassifier.ResolveSite(name);
        if(site!=null)return new(OpenRoute.Website,site.DisplayName,site);
        if(request.Kind==OpenKind.Website)
            return new(OpenRoute.Clarify,name,Reason:$"What is the website address for “{name}”?");
        string labelKey=Command.LabelKey(name);
        var exact=visibleLabels.Where(label=>Command.LabelKey(label)==labelKey).ToArray();
        if(exact.Length==1)return new(OpenRoute.Control,exact[0]);
        if(exact.Length>1)return new(OpenRoute.Clarify,name,Reason:$"Several visible controls are named “{name}”. Specify which one.");
        if(request.Kind==OpenKind.Visible)return new(OpenRoute.Clarify,name,Reason:$"I could not locate “{name}” in the current window.");
        // Browser-local nouns must never silently turn into unrelated OS apps.
        if(browser && Regex.IsMatch(name,@"^(?:settings?|preferences|history|downloads?|bookmarks?|extensions?|profiles?|tabs?|calendar|files?|store|code|设置|設定|历史|歷史|下载|下載|书签|書籤|扩展|擴充|文件|日历|日曆)$",O))
            return new(OpenRoute.Clarify,name,Reason:$"I couldn't locate “{name}” on this page. Say which visible control or explicitly name an app.");
        if(exactApplication(name))return new(OpenRoute.Application,name);
        // A fuzzy match is a suggestion, never permission to navigate or launch.
        if(allowFuzzy && TargetClassifier.ResolveSiteFuzzy(name,out bool changed) is { } suggested&&changed)
            return new(OpenRoute.Clarify,name,Reason:$"Did you mean {suggested.DisplayName}? Say open {suggested.DisplayName} to confirm.");
        if(allowFuzzy && fuzzyApplication?.Invoke(name) is { } guessed)
            return new(OpenRoute.Clarify,name,Reason:$"Did you mean the app “{guessed}”? Say launch {guessed} to confirm.");
        return new(OpenRoute.Clarify,name,Reason:windowAvailable
            ? $"I couldn't find “{name}” in the current window or installed apps. If it's a website, give its address."
            : $"No installed app or known website exactly matches “{name}”. Give its website address or exact app name.");
    }
}
