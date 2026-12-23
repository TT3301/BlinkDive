import Foundation

/// Exact website identity. A site is never interpreted as an application
/// simply because the user said "open". Unknown names require an address.
public enum WebsiteTarget {
    private static let entries: [(String, [String])] = [
        ("https://www.youtube.com/", ["youtube", "YouTube", "yt", "you tube", "油管", "優管", "优管"]),
        ("https://www.google.com/", ["google", "Google", "谷歌", "google search", "谷歌搜索", "谷歌搜尋"]),
        ("https://github.com/", ["github", "GitHub", "git hub"]),
        ("https://www.bilibili.com/", ["bilibili", "Bilibili", "b站", "b 站", "哔哩哔哩", "嗶哩嗶哩"]),
        ("https://chatgpt.com/", ["chatgpt", "ChatGPT", "chat gpt"]),
        ("https://openai.com/", ["openai", "OpenAI"]),
        ("https://www.reddit.com/", ["reddit", "Reddit"]),
        ("https://x.com/", ["x", "X", "twitter", "x.com"]),
        ("https://www.facebook.com/", ["facebook", "Facebook", "臉書", "脸书"]),
        ("https://www.instagram.com/", ["instagram", "Instagram"]),
        ("https://www.netflix.com/", ["netflix", "Netflix", "網飛", "网飞"]),
        ("https://www.twitch.tv/", ["twitch", "Twitch"]),
        ("https://www.wikipedia.org/", ["wikipedia", "Wikipedia", "wiki", "維基百科", "维基百科"]),
        ("https://www.amazon.com/", ["amazon", "Amazon", "亞馬遜", "亚马逊"]),
        ("https://www.baidu.com/", ["baidu", "Baidu", "百度"]),
        ("https://www.bing.com/", ["bing", "Bing", "必應", "必应"]),
        ("https://www.zhihu.com/", ["zhihu", "Zhihu", "知乎"]),
        ("https://weibo.com/", ["weibo", "Weibo", "微博"]),
        ("https://www.taobao.com/", ["taobao", "Taobao", "淘寶", "淘宝"]),
        ("https://www.jd.com/", ["jd", "JD", "京東", "京东"]),
        ("https://stackoverflow.com/", ["stackoverflow", "Stack Overflow", "stack overflow"]),
        ("https://mail.google.com/", ["gmail", "Gmail"]),
        ("https://www.yahoo.com/", ["yahoo", "Yahoo", "雅虎"]),
        ("https://duckduckgo.com/", ["duckduckgo", "DuckDuckGo"])
    ]
    public static func knownAddress(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？"))
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for suffix in [" website", " site", " webpage", "网站", "網站", "网页", "網頁"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        if name.hasPrefix("the ") { name = String(name.dropFirst(4)) }
        for prefix in ["website ", "site ", "webpage ", "网站", "網站"] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        guard !name.isEmpty else { return nil }
        return entries.first { entry in entry.1.contains { $0.lowercased() == name } }?.0
    }
}
