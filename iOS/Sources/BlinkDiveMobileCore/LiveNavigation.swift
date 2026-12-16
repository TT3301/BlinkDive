import Foundation

/// The fast path is deliberately finite. A language model cannot supply or
/// modify the steps that run from a live microphone without a review screen.
public struct LiveNavigation: Equatable, Codable, Sendable {
    public enum Destination: String, CaseIterable, Codable, Sendable {
        case settings, general, about, version, model, serial
        case notes, maps, calculator, clock, calendar, safari, reminders, photos, weather, music, files, appStore

        public var settingsDepth: Int? {
            switch self {
            case .settings: 0
            case .general: 1
            case .about, .serial, .version, .model: 2
            default: nil
            }
        }
        public var names: [String] {
            switch self {
            case .settings: ["Settings", "设置", "設定"]
            case .general: ["General", "通用", "一般"]
            case .about: ["About", "关于本机", "關於本機"]
            case .version: ["iOS Version", "iOS 版本", "iOS 版本"]
            case .model: ["Model Name", "型号名称", "機型名稱"]
            case .serial: ["Serial Number", "序列号", "序號"]
            case .notes: ["Notes", "备忘录", "備忘錄"]
            case .maps: ["Maps", "地图", "地圖"]
            case .calculator: ["Calculator", "计算器", "計算機"]
            case .clock: ["Clock", "时钟", "時鐘"]
            case .calendar: ["Calendar", "日历", "行事曆"]
            case .safari: ["Safari", "Safari", "Safari"]
            case .reminders: ["Reminders", "提醒事项", "提醒事項"]
            case .photos: ["Photos", "照片", "照片"]
            case .weather: ["Weather", "天气", "天氣"]
            case .music: ["Music", "音乐", "音樂"]
            case .files: ["Files", "文件", "檔案"]
            case .appStore: ["App Store", "App Store", "App Store"]
            }
        }
        public var identifier: String {
            switch self {
            case .settings, .general, .about, .version, .model, .serial: "com.apple.Preferences"
            case .notes: "com.apple.mobilenotes"
            case .maps: "com.apple.Maps"
            case .calculator: "com.apple.calculator"
            case .clock: "com.apple.mobiletimer"
            case .calendar: "com.apple.mobilecal"
            case .safari: "com.apple.mobilesafari"
            case .reminders: "com.apple.reminders"
            case .photos: "com.apple.mobileslideshow"
            case .weather: "com.apple.weather"
            case .music: "com.apple.Music"
            case .files: "com.apple.DocumentsApp"
            case .appStore: "com.apple.AppStore"
            }
        }
        public var isField: Bool { self == .serial || self == .model || self == .version }
        public func title(_ locale: Locale) -> String {
            guard locale.language.languageCode?.identifier == "zh" else { return names[0] }
            return names[locale.language.script?.identifier == "Hant" ? 2 : 1]
        }
    }

    public enum Launch: String, Codable, Sendable { case direct, home, spotlight }
    public let destination: Destination
    public let launch: Launch

    public init(_ destination: Destination, launch: Launch = .direct) {
        self.destination = destination
        self.launch = launch
    }

    public var plan: PhonePlan {
        let depth = destination.settingsDepth ?? 0
        var steps: [PhonePlan.Step] = [.init(.launch, destination.identifier)]
        if depth > 0 { steps.append(.init(.tap, "General")) }
        if depth > 1 { steps.append(.init(.tap, "About")) }
        let expected: String
        switch destination {
        case .settings: expected = "General"
        case .general: expected = "About"
        case .about: expected = "iOS Version"
        default: expected = destination.names[0]
        }
        // Only constant bundle identifiers, steps and labels above enter here.
        return try! PhonePlan(steps: steps, expected: expected)
    }

    public static func mentionsSerial(_ text: String) -> Bool {
        let compact = text.lowercased().filter { !$0.isWhitespace }
        return ["序列号", "序列號", "序號", "serialnumber"].contains { compact.contains($0) }
    }

    public static func parse(_ text: String) -> Self? {
        let raw = PhonePlan.stripped(text) ?? text
        guard raw.utf16.count <= 180 else { return nil }
        var s = raw.lowercased().filter { !$0.isWhitespace && !"，,。！!、？?；;.".contains($0) }
        // Preserve negations and any unrecognized material. The full
        // utterance must match a literal route before it can be run.
        var launch: Launch = .direct
        func consume(_ words: [String]) -> Bool {
            guard let word = words.first(where: { s.hasPrefix($0) }) else { return false }
            s.removeFirst(word.count)
            return true
        }
        _ = consume(["请帮我","請幫我","帮我","幫我","请","請","please","canyou"])
        if s.hasPrefix("把"), s.hasSuffix("打开") {
            s = "打开" + String(s.dropFirst().dropLast(2))
        }
        if consume(["从桌面搜索","在桌面搜索","下拉搜索","用聚焦搜索","在主屏幕搜索","spotlight","searchspotlightfor","從桌面搜尋"]) {
            launch = .spotlight
        } else if consume(["从桌面","在桌面","回到桌面","桌面上","從桌面","在主屏幕","fromhome"]) {
            launch = .home
            _ = consume(["上"])
            _ = consume(["找到","找","滑动找到","滑到"])
        }
        var last: Destination?
        var depth = -1
        while !s.isEmpty {
            _ = consume(["然后再","然後再","然后","然後","接下来","接下來","接着","接著","再","andthen","then","and"])
            let command = consume(["我要看一下","我想看一下","我想看看","我想看","我要看","我想知道","给我看一下","幫我看看","让我看看","帮我看看","帮我查一下","我想查一下","帮我看一下","看一眼","给我读一下","帮我读一下","告诉我","告訴我","查看一下","看一下","查一下","读一下","读出","念一下","看看","查看","读取","讀取","向下滑到","往下滑到","滑动到","滑动至","下滑到","滚动到","捲動到","滑到","找到","进入","進入","打开","打開","点开","點開","点击","點擊","轻点","點按","点","點","showme","whatsmy","whatismy","tellme","readout","read","check","openthe","open","launch","goto","scrollto","tap","show"])
            _ = consume(["一下", "我的手机的", "我的手机", "本机的", "手机的", "这台iphone的", "我的", "手机", "the", "my"])
            var hit: Destination?
            if consume(["系统设置","系統設定","设置","設定","settings"]) { hit = .settings }
            else if consume(["通用","一般","general"]) { hit = .general }
            else if consume(["关于本机","關於本機","本机","本機","about"]) { hit = .about }
            else if consume(["序列号","序列號","序號","serialnumber"]) { hit = .serial }
            else if consume(["系统版本","系統版本","ios版本","iosversion","软件版本","版本号"]) { hit = .version }
            else if consume(["型号名称","機型名稱","型号","機型","modelname"]) { hit = .model }
            else if last == nil, command || launch != .direct {
                hit = Destination.allCases.first { app in
                    app.settingsDepth == nil && app.names.contains { $0.lowercased().replacingOccurrences(of: " ", with: "") == s }
                }
                if let hit { return Self(hit, launch: launch) }
            }
            guard let hit else { return nil }
            let order = hit.isField ? 3 : hit.settingsDepth ?? -1
            guard order > depth else { return nil }
            depth = order
            last = hit
            _ = consume(["里面的","里的","下的","的","里面","里"])
            if hit.isField { _ = consume(["是多少","是什么","是什麼","多少"]) }
        }
        return last.map { Self($0, launch: launch) }
    }

    public func progress(_ index: Int, locale: Locale) -> String {
        let zh = locale.language.languageCode?.identifier == "zh"
        if index == 0 && launch == .home { return zh ? "在主屏幕查找" : "Finding on Home Screen" }
        if index == 0 && launch == .spotlight { return zh ? "正在使用系统搜索" : "Searching Spotlight" }
        if index == 0 && destination.isField {
            return (zh ? "查找" : "Finding ") + destination.title(locale)
        }
        if index == 0 { return (zh ? "打开" : "Opening ") + destination.title(locale) }
        let label: Destination = index == 1 ? .general : .about
        return (zh ? "打开" : "Opening ") + label.title(locale)
    }

    /// A spoken identifier is never copied into chat history, the Island,
    /// saved skills or an assistant's previous exchange.
    public func reply(_ receipt: DeviceReceipt, locale: Locale) -> (speech: String, history: String)? {
        guard receipt.verifies(plan) else { return nil }
        let label = destination.title(locale)
        let zh = locale.language.languageCode?.identifier == "zh"
        let text = destination.isField ? label + (zh ? "是 " : " is ") + receipt.value :
            (zh ? "已打开" : "Opened ") + label
        if destination == .serial {
            return (label + (zh ? "是 " : " is ") + receipt.value.map(String.init).joined(separator: "，"),
                    zh ? "已读取序列号，记录中已隐藏" : "Serial number read on device and hidden from history")
        }
        return (text, text)
    }
}
