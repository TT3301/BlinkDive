import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum Intent: Equatable {
    case stop
    case scroll(up: Bool, amount: ScrollAmount)
    case repeatScroll(scale: Double)
    case point(String), click(String), type(String), typeIn(String, target: String, submit: Bool), task(String), sequence(String)
    case key(KeyboardKey)
    case shortcut(KeyboardShortcut)
    case openApplication(String)
    case openAddress(String)
    case clickAtPointer(PointClickKind)
    case browserCommand(BrowserCommand)
    case clickPoint(x: Int, y: Int, target: String?, kind: PointClickKind)
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int, target: String?)
    case pressInOrder(String)
    case ask(String, followUp: Bool)
    case follow(String, seconds: Int)

    public static func requestText(_ utterance: String) -> String {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.replacingOccurrences(
            of: #"(?i)^(?:(?:can|could|would) you\s+|i (?:want|need|would like) to\s+|i['’]d like to\s+)?(?:please[,\s]+)?"#,
            with: "", options: .regularExpression)
    }

    public static func parse(_ utterance: String) -> Intent {
        let text = requestText(utterance)
        let key = normalize(text)
        if ["stop", "cancel"].contains(key) { return .stop }
        if text.unicodeScalars.contains(where: { (0x4e00...0x9fff).contains($0.value) }),
           let chinese = parseChinese(text) { return chinese }
        if let scroll = parseScroll(text) { return scroll }
        if let keyboardKey = Self.keyboardKeys[key] { return .key(keyboardKey) }
        if let shortcut = Self.keyboardShortcuts[key] { return .shortcut(shortcut) }
        if let pointerClick = Self.pointerClicks[key] { return .clickAtPointer(pointerClick) }
        if let browser = Self.browserCommands[key] { return .browserCommand(browser) }
        if let application = parseOpenApplication(text) { return application }
        if let address = parseOpenAddress(text) { return address }

        if let point = parseClickPoint(text) { return point }
        if let drag = parseDragPoint(text) { return drag }
        if text.lowercased().hasPrefix("type ") {
            if let typed = parseTypeIn(text) { return typed }
            return .type(unquoted(String(text.dropFirst(5))))
        }
        if text.range(of: #"(?i)\b(?:actually|i mean)[, ]+(?:stop|cancel)[.!?]*$"#,
                      options: .regularExpression) != nil { return .stop }
        if text.lowercased().hasPrefix("task ") { return .task(String(text.dropFirst(5))) }
        if text.lowercased().hasPrefix("follow "),
           text.range(of: #"(?i)^follow up[,:]"#, options: .regularExpression) == nil,
           let range = text.range(of: #"(?i) for ([1-9]|[1-5][0-9]|60) seconds?\.?$"#, options: .regularExpression),
           let duration = Int(text[range].split(separator: " ")[1]) {
            let label = text[..<range.lowerBound].dropFirst(7).trimmingCharacters(in: .whitespaces)
            guard !normalize(label).isEmpty, label.count <= 120,
                  label.rangeOfCharacter(from: .controlCharacters) == nil else { return .stop }
            return .follow(label, seconds: duration)
        }
        // Keep command words inside a question out of the action parser.
        if let prefix = text.range(of: #"(?i)^(?:ask|follow[ -]up)(?:[,:]\s*|\s+|$)"#,
                                   options: .regularExpression) {
            return .ask(String(text[prefix.upperBound...]), followUp: text.lowercased().hasPrefix("follow"))
        }
        if let prefix = text.range(of: #"(?i)^press in order:\s*"#, options: .regularExpression) {
            return .pressInOrder(String(text[prefix.upperBound...]))
        }
        if text.range(of: #"(?i)\s+then\s+"#, options: .regularExpression) != nil {
            if let replacement = correctedTarget(text),
               replacement.range(of: #"(?i)^(?:ask|follow[ -]up)(?:[,:]\s*|\s+|$)"#,
                                 options: .regularExpression) != nil {
                return parse(replacement)
            }
            return .sequence(text)
        }
        if let replacement = correctedTarget(text), !replacement.isEmpty {
            return parse(replacement)
        }
        for (prefix, makeIntent) in prefixes where text.lowercased().hasPrefix(prefix) {
            let value = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return makeIntent(value)
        }
        return .point(text)
    }

    /// Mandarin voice commands map onto the same intent structures as
    /// English: the labels they carry are matched against the on-screen text
    /// downstream, which is language-agnostic. Speech recognition in Chinese
    /// reaches this parser through the system-locale Apple Speech fallback.
    /// Command markers may ignore spaces, but labels and typed payloads keep
    /// the original spacing so "Save As" and "hello world" stay intact.
    private static func parseChinese(_ text: String) -> Intent? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let flat = compactChinese(trimmed)
        if ["停止", "取消", "停", "停下来", "停下"].contains(flat) { return .stop }
        if ["继续", "再来一次", "再来", "继续滚动"].contains(flat) { return .repeatScroll(scale: 1) }
        if ["再来一点", "再来一点儿"].contains(flat) { return .repeatScroll(scale: 0.5) }
        if flat == "回车" || flat == "按回车" || flat == "确认键" { return .key(.return) }
        if flat == "空格" || flat == "按空格" { return .key(.space) }
        if flat == "制表" || flat == "切换键" { return .key(.tab) }
        if flat == "退出键" { return .key(.escape) }
        if flat == "向上箭头" || flat == "上箭头" { return .key(.up) }
        if flat == "向下箭头" || flat == "下箭头" { return .key(.down) }
        if flat == "向左箭头" || flat == "左箭头" { return .key(.left) }
        if flat == "向右箭头" || flat == "右箭头" { return .key(.right) }

        if let corrected = correctedChinese(trimmed) { return parse(corrected) }
        if let sequence = parseChineseSequence(trimmed) { return sequence }
        if let typed = parseChineseTypeIn(trimmed) { return typed }

        for marker in ["输入", "打字"] {
            if let value = chineseRemainder(after: marker, in: trimmed) {
                let payload = unquoted(value)
                if !payload.isEmpty { return .type(payload) }
            }
        }
        for marker in ["点击", "点一下", "按下", "选择", "按", "点"] {
            if let label = chineseRemainder(after: marker, in: trimmed), !label.isEmpty {
                return .click(label)
            }
        }
        for marker in ["启动", "啟動"] {
            if let name = chineseRemainder(after: marker, in: trimmed), ApplicationMatch.validRequest(name) {
                return .openApplication(name)
            }
        }
        for marker in ["打开", "打開", "开启", "開啟", "访问", "訪問"] {
            if let label = chineseRemainder(after: marker, in: trimmed), !label.isEmpty {
                for suffix in ["应用", "應用", "软件", "軟體"] where label.hasSuffix(suffix) {
                    let name = String(label.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return ApplicationMatch.validRequest(name) ? .openApplication(name) : .stop
                }
                if let address = parseOpenAddress("open " + label) { return address }
                return .click(label)
            }
        }
        if flat == "打印" { return .click("打印") }
        if let label = chineseRemainder(after: "打印", in: trimmed), !label.isEmpty {
            return .click(label)
        }

        if flat.contains("滚") || flat.contains("翻页") || flat.contains("滑动") {
            if flat.contains("上一页") || flat.contains("往回翻") { return .scroll(up: true, amount: .pages(1)) }
            if flat.contains("下一页") || flat.contains("翻页") { return .scroll(up: false, amount: .pages(1)) }
            let small = flat.contains("一点")
            let slow = flat.contains("慢") || flat.contains("缓缓") || flat.contains("緩緩")
            if slow {
                guard !["不要","别","別","停止","取消","不许","不許","如果","除非"].contains(where:{flat.contains($0)}) else{return nil}
                let up=flat.contains("上"),down=flat.contains("下")
                if up != down {return .scroll(up:up,amount:.slowLines(small ? 2 : 5))}
                return nil
            }
            if flat.contains("上") { return .scroll(up: true, amount: .lines(small ? 2 : 5)) }
            if flat.contains("下") { return .scroll(up: false, amount: .lines(small ? 2 : 5)) }
        }
        if flat == "上一页" { return .scroll(up: true, amount: .pages(1)) }
        if flat == "下一页" { return .scroll(up: false, amount: .pages(1)) }
        return nil
    }

    private static let chinesePunctuation = CharacterSet(charactersIn: "。！？，,.!?")

    private static func compactChinese(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: chinesePunctuation)
    }

    /// Consume a Chinese command marker, allowing spaces between its characters,
    /// then return the untouched remainder so Latin labels keep their spaces.
    private static func chineseRemainder(after marker: String, in text: String) -> String? {
        var index = text.startIndex
        for character in marker {
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex, text[index] == character else { return nil }
            index = text.index(after: index)
        }
        let rest = String(text[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: chinesePunctuation)
        return rest
    }

    private static func parseChineseTypeIn(_ text: String) -> Intent? {
        let patterns = [
            #"^在\s*(.+?)\s*(?:里|中)?\s*输入\s*(.+)$"#,
            #"^输入\s*(.+)\s*到\s*(.+)$"#
        ]
        for (offset, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  match.numberOfRanges == 3,
                  let first = Range(match.range(at: 1), in: text),
                  let second = Range(match.range(at: 2), in: text)
            else { continue }
            let target = String(text[offset == 0 ? first : second])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: chinesePunctuation)
            let value = unquoted(String(text[offset == 0 ? second : first])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: chinesePunctuation))
            guard !value.isEmpty, value.utf16.count <= 128,
                  value.rangeOfCharacter(from: .controlCharacters) == nil,
                  !target.isEmpty, target.utf16.count <= 80,
                  target.rangeOfCharacter(from: .controlCharacters) == nil
            else { return nil }
            return .typeIn(value, target: target, submit: false)
        }
        return nil
    }

    private static func parseChineseSequence(_ text: String) -> Intent? {
        let separators = ["然后", "接着", "之后"]
        guard separators.contains(where: { text.contains($0) }) else { return nil }
        var parts = [text]
        for separator in separators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        let commands = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard commands.count >= 2 else { return nil }
        let clicks = commands.compactMap { part -> String? in
            switch parse(part) {
            case .click(let label): return label
            default: return nil
            }
        }
        guard clicks.count == commands.count else { return nil }
        return .sequence(clicks.map { "Click \($0)" }.joined(separator: " then "))
    }

    private static func correctedChinese(_ text: String) -> String? {
        let markers = ["其实", "不对", "不是", "改成", "应该"]
        guard let marker = markers.compactMap({ text.range(of: $0, options: .backwards) }).max(by: {
            $0.lowerBound < $1.lowerBound
        }) else { return nil }
        let replacement = String(text[marker.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: chinesePunctuation)
        guard !replacement.isEmpty else { return nil }
        if parseChinese(replacement) != nil || parseScroll(replacement) != nil { return replacement }
        let prefix = String(text[..<marker.lowerBound])
        if case .click = parseChinese(prefix) { return "点击" + replacement }
        if case .type = parseChinese(prefix) { return "输入" + replacement }
        return replacement
    }

    private static func parseScroll(_ text: String) -> Intent? {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        if ["again", "once more", "one more time", "keep going", "keep scrolling", "scroll more"].contains(lower) {
            return .repeatScroll(scale: 1)
        }
        if ["a little more", "little more"].contains(lower) { return .repeatScroll(scale: 0.5) }
        for (direction,up) in [("down",false),("up",true)] {
            if ["scroll \(direction) slowly","slowly scroll \(direction)","scroll slowly \(direction)",
                "go \(direction) slowly","scroll \(direction) gently","scroll \(direction) a little at a time"].contains(lower) {
                return .scroll(up:up,amount:.slowLines(5))
            }
        }
        if lower == "page down" { return .scroll(up: false, amount: .pages(1)) }
        if lower == "page up" { return .scroll(up: true, amount: .pages(1)) }
        if ["another page", "one more page"].contains(lower) { return .scroll(up: false, amount: .pages(1)) }
        var rest: Substring?
        var up = false
        for (prefix, direction) in [("scroll down ", false), ("scroll up ", true), ("go down ", false), ("go up ", true)] {
            if lower.hasPrefix(prefix) {
                rest = Substring(text.dropFirst(prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: " .!?")))
                up = direction
                break
            }
        }
        if rest == nil {
            if lower == "scroll down" || lower == "go down" { return .scroll(up: false, amount: .lines(5)) }
            if lower == "scroll up" || lower == "go up" { return .scroll(up: true, amount: .lines(5)) }
            return nil
        }
        guard let value = rest.map(String.init)?.lowercased(), !value.isEmpty else { return nil }
        if ["a little", "a little bit", "little", "a bit", "bit"].contains(value) {
            return .scroll(up: up, amount: .lines(1))
        }
        if value == "more" { return .scroll(up: up, amount: .lines(5)) }
        if value == "a lot" { return .scroll(up: up, amount: .lines(8)) }
        if ["a page", "page", "a full page", "full page"].contains(value) {
            return .scroll(up: up, amount: .pages(1))
        }
        if value == "half a page" || value == "half page" { return .scroll(up: up, amount: .pages(0.5)) }
        let numberWords = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5]
        let tokens = value.split(separator: " ").map(String.init)
        if tokens.count == 2, let count = numberWords[tokens[0]] ?? Int(tokens[0]), (1...10).contains(count),
           ["times", "notches", "steps", "lines"].contains(tokens[1]) {
            return .scroll(up: up, amount: .lines(count))
        }
        if tokens.count == 2, let count = numberWords[tokens[0]] ?? Int(tokens[0]), (1...3).contains(count), tokens[1] == "pages" {
            return .scroll(up: up, amount: .pages(Double(count)))
        }
        return nil
    }

    private static func parseClickPoint(_ text: String) -> Intent? {
        let lower = text.lowercased()
        let forms: [(prefix: String, kind: PointClickKind)] = [
            ("click point ", .single),
            ("double click point ", .double),
            ("right click point ", .secondary),
            ("secondary click point ", .secondary)
        ]
        guard let form = forms.first(where: { lower.hasPrefix($0.prefix) }) else { return nil }
        let rest = text.dropFirst(form.prefix.count).trimmingCharacters(in: .whitespaces)
        let pieces = rest.components(separatedBy: " for ")
        guard let first = pieces.first else { return nil }
        let tokens = first.replacingOccurrences(of: ",", with: " ")
            .split { $0.isWhitespace }
            .map(String.init)
        guard tokens.count == 2, let x = Int(tokens[0]), let y = Int(tokens[1]),
              (0...1000).contains(x), (0...1000).contains(y) else { return nil }
        var target: String?
        if pieces.count > 1 {
            let value = pieces.dropFirst().joined(separator: " for ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.utf16.count <= 80,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            target = value
        }
        return .clickPoint(x: x, y: y, target: target, kind: form.kind)
    }

    private static func unquoted(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return trimmed }
        if (trimmed.first == "\"" && trimmed.last == "\"") ||
            (trimmed.first == "'" && trimmed.last == "'") ||
            (trimmed.first == "“" && trimmed.last == "”") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func parseTypeIn(_ text: String) -> Intent? {
        var rest = Substring(text.dropFirst(5))
        var submit = false
        let submitSuffixes = [
            " then press return", " and press return", " then hit return", " and hit return",
            " then press enter", " and press enter", " then hit enter", " and hit enter"
        ]
        if let suffix = submitSuffixes.first(where: { rest.lowercased().hasSuffix($0) }) {
            rest = rest.dropLast(suffix.count)
            submit = true
        }
        guard let separator = rest.range(of: " in ", options: .backwards) else { return nil }
        let value = unquoted(String(rest[..<separator.lowerBound]))
        let target = rest[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let targetKey = target.lowercased()
        let namesField = ["search", "field", "box", "input", "editor", "text area", "textarea", "address bar"]
            .contains { targetKey.contains($0) }
        guard !value.isEmpty, value.utf16.count <= 128,
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !target.isEmpty, target.utf16.count <= 80,
              target.rangeOfCharacter(from: .controlCharacters) == nil, namesField
        else { return nil }
        return .typeIn(value, target: target, submit: submit)
    }

    private static func parseOpenAddress(_ text: String) -> Intent? {
        let lower = text.lowercased()
        var value: String?
        for prefix in ["open ", "go to ", "visit "] where lower.hasPrefix(prefix) {
            value = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        if let name = value, let site = WebsiteTarget.knownAddress(name) { return .openAddress(site) }
        guard var address = value, !address.isEmpty, address.utf16.count <= 2048,
              address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              address.rangeOfCharacter(from: .controlCharacters) == nil,
              !address.contains("@") else { return nil }
        if !address.lowercased().hasPrefix("http://") && !address.lowercased().hasPrefix("https://") {
            // Dictation often adds a sentence period to a bare host. Drop one
            // trailing period only when the host still has a real dot.
            if address.hasSuffix("."), address.dropLast().contains(".") { address.removeLast() }
            guard let components = URLComponents(string: "https://" + address),
                  let host = components.host, host.contains("."),
                  host.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
                  host.split(separator: ".").allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-") }),
                  let topLevel = host.split(separator: ".").last, topLevel.count >= 2,
                  topLevel.range(of: #"^[A-Za-z]+$"#, options: .regularExpression) != nil
            else { return nil }
            address = "https://" + address
        }
        guard let components = URLComponents(string: address),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host?.isEmpty == false, components.user == nil, components.password == nil
        else { return nil }
        return .openAddress(address)
    }

    private static func parseOpenApplication(_ text: String) -> Intent? {
        let lower = text.lowercased()
        var name: String?
        if lower.hasPrefix("launch ") {
            name = String(text.dropFirst(7))
        } else if lower.hasPrefix("open the "), lower.hasSuffix(" app") {
            name = String(text.dropFirst(9).dropLast(4))
        } else if lower.hasPrefix("open "), lower.hasSuffix(" app") {
            name = String(text.dropFirst(5).dropLast(4))
        }
        guard let value = name?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard ApplicationMatch.validRequest(value), !value.isEmpty else { return .stop }
        return .openApplication(value)
    }

    private static func parseDragPoint(_ text: String) -> Intent? {
        let lower = text.lowercased()
        guard lower.hasPrefix("drag point ") else { return nil }
        let rest = text.dropFirst(11).trimmingCharacters(in: .whitespaces)
        let targetPieces = rest.components(separatedBy: " for ")
        guard let movement = targetPieces.first else { return nil }
        let ends = movement.components(separatedBy: " to ")
        guard ends.count == 2 else { return nil }
        func coordinates(_ value: String) -> (Int, Int)? {
            let tokens = value.replacingOccurrences(of: ",", with: " ")
                .split { $0.isWhitespace }
                .map(String.init)
            guard tokens.count == 2, let x = Int(tokens[0]), let y = Int(tokens[1]),
                  (0...1000).contains(x), (0...1000).contains(y) else { return nil }
            return (x, y)
        }
        guard let from = coordinates(ends[0]), let to = coordinates(ends[1]) else { return nil }
        var target: String?
        if targetPieces.count > 1 {
            let value = targetPieces.dropFirst().joined(separator: " for ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.utf16.count <= 80,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            target = value
        }
        return .drag(fromX: from.0, fromY: from.1, toX: to.0, toY: to.1, target: target)
    }

    private static let browserCommands: [String: BrowserCommand] = [
        "back": .back,
        "goback": .back,
        "forward": .forward,
        "goforward": .forward,
        "reload": .reload,
        "reloadpage": .reload,
        "refresh": .reload,
        "refreshpage": .reload,
        "newtab": .newTab,
        "opennewtab": .newTab,
        "zoomin": .zoomIn,
        "zoomout": .zoomOut,
        "find": .find,
        "findonthispage": .find,
        "findinthispage": .find,
        "openthefindbar": .find,
        "openfindbar": .find,
        "showfindbar": .find,
        "searchthispage": .find,
        "searchonthispage": .find,
        "nexttab": .nextTab,
        "gotonexttab": .nextTab,
        "switchtonexttab": .nextTab,
        "previoustab": .previousTab,
        "prevtab": .previousTab,
        "gotoprevioustab": .previousTab,
        "switchtoprevioustab": .previousTab
    ]

    private static let pointerClicks: [String: PointClickKind] = [
        "click": .single,
        "doubleclick": .double,
        "rightclick": .secondary,
        "secondaryclick": .secondary
    ]

    private static let keyboardShortcuts: [String: KeyboardShortcut] = [
        "presscommandspace": .commandSpace,
        "presscmdspace": .commandSpace,
        "presscommanda": .commandA,
        "presscmda": .commandA,
        "presscommandc": .commandC,
        "presscmdc": .commandC,
        "presscommandv": .commandV,
        "presscmdv": .commandV,
        "presscommandx": .commandX,
        "presscmdx": .commandX,
        "presscommandz": .commandZ,
        "presscmdz": .commandZ,
        "presscommandshiftz": .commandShiftZ,
        "presscmdshiftz": .commandShiftZ,
        "presscommandf": .commandF,
        "presscmdf": .commandF,
        "presscommands": .commandS,
        "presscmds": .commandS,
        "presscommandn": .commandN,
        "presscmdn": .commandN,
        "presscommando": .commandO,
        "presscmdo": .commandO,
        "undo": .commandZ,
        "undothat": .commandZ,
        "redo": .commandShiftZ,
        "redothat": .commandShiftZ
    ]

    private static let keyboardKeys: [String: KeyboardKey] = [
        "pressreturn": .return,
        "pressenter": .return,
        "pressescape": .escape,
        "pressesc": .escape,
        "presstab": .tab,
        "pressspace": .space,
        "pressspacebar": .space,
        "pressup": .up,
        "pressuparrow": .up,
        "pressdown": .down,
        "pressdownarrow": .down,
        "pressleft": .left,
        "pressleftarrow": .left,
        "pressright": .right,
        "pressrightarrow": .right
    ]

    private static let correction = try! NSRegularExpression(pattern: #"(?i)\b(?:actually|i mean)\b[\s,.:;…—–-]*"#)

    static func corrections(in text: String) -> [Range<String.Index>] {
        let matches = correction.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { Range($0.range, in: text) }
    }

    static func latestPrefix(before changes: [Range<String.Index>], in text: String) -> String? {
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var start = text.startIndex
        var activePrefix: String?
        for marker in changes {
            let segment = requestText(String(text[start..<marker.lowerBound].trimmingCharacters(in: separators)))
            if segment.range(of: #"(?i)^(?:ask|follow[ -]up)(?:[,:]\s*|\s+|$)"#,
                             options: .regularExpression) != nil {
                activePrefix = segment.lowercased().hasPrefix("follow") ? "follow up " : "ask "
            } else if let (prefix, _) = prefixes.first(where: { segment.lowercased().hasPrefix($0.0) }) {
                activePrefix = prefix
            }
            start = marker.upperBound
        }
        return activePrefix
    }

    // Preserve the latest verb as well as the label. Both the local resolver
    // and a fallback model must see only the revised request.
    static func correctedTarget(_ text: String) -> String? {
        let changes = corrections(in: text)
        guard let change = changes.last,
              let prefix = latestPrefix(before: changes, in: text) else { return nil }
        let replacement = requestText(String(text[change.upperBound...]))
        let key = normalize(replacement)
        if key.isEmpty || ["stop", "cancel"].contains(key) || parseScroll(replacement) != nil ||
            prefixes.contains(where: { replacement.lowercased().hasPrefix($0.0) }) ||
            replacement.range(of: #"(?i)^(?:ask|follow[ -]up)(?:[,:]\s*|\s+|$)"#,
                              options: .regularExpression) != nil {
            return replacement
        }
        return prefix + replacement
    }

    static let prefixes: [(String, (String) -> Intent)] = [
        ("click on ", Intent.click), ("click ", Intent.click),
        ("open ", Intent.click), ("select ", Intent.click), ("choose ", Intent.click),
        ("press ", Intent.click), ("go to ", Intent.click), ("switch to ", Intent.click),
        ("view ", Intent.click), ("navigate to ", Intent.click), ("visit ", Intent.click),
        ("take me to ", Intent.click), ("bring up ", Intent.click),
        ("go back to ", Intent.click), ("return to ", Intent.click),
        ("show me ", Intent.point), ("where is ", Intent.point),
        ("point to ", Intent.point), ("find ", Intent.point)
    ]
}

public func normalize(_ text: String) -> String {
    let folded = text.folding(options: [.caseInsensitive, .widthInsensitive],
                              locale: Locale(identifier: "en_US_POSIX"))
    let trimmed = folded.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,‘’“”\""))
    return trimmed.filter { !$0.isWhitespace }
}

public struct Label: Equatable, Sendable {
    public let text: String
    public let actionRole: String?
    public let semanticRole: String?
    public let isChecked: Bool?
    public let isFocused: Bool?
    public let isStaticText: Bool
    /// Window-local coordinates, in points, with a top-left origin.
    public let rect: CGRect
    // OCR can narrow the highlight, but the entire control still receives clicks.
    private var controlBounds: CGRect?

    public init(_ text: String, _ rect: CGRect, actionRole: String? = nil, isChecked: Bool? = nil,
                isStaticText: Bool = false, isFocused: Bool? = nil, semanticRole: String? = nil) {
        self.text = text
        self.rect = rect
        self.actionRole = actionRole
        self.semanticRole = semanticRole
        self.isChecked = isChecked
        self.isFocused = isFocused
        self.isStaticText = isStaticText
    }

    public var isEditableTarget: Bool {
        ["AXTextField", "AXTextArea", "AXComboBox"].contains(semanticRole ?? actionRole)
    }

    /// Browser pages often hide the AX tree, so OCR labels arrive without a
    /// role. Those labels can still name a field; execution later requires a
    /// focused editable control overlapping the clicked rect.
    public var canAcceptTypedInput: Bool {
        if isEditableTarget { return true }
        guard actionRole == nil else { return false }
        return semanticRole != "AXSecureTextField"
    }

    func sameLocation(as other: Label) -> Bool {
        actionRole == other.actionRole &&
            rect.contains(CGPoint(x: other.rect.midX, y: other.rect.midY)) &&
            other.rect.contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    func hasCompetingControl(in labels: [Label]) -> Bool {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return labels.contains { other in
            other.actionRole != nil && (other.controlBounds ?? other.rect).contains(center) && other != self
        }
    }

    /// Preserve distinct locations. Use the control's spelling and the OCR text box when both agree.
    public static func merge(_ recognized: [Label], _ accessible: [Label]) -> [Label] {
        var locations = [String: [Int]]()
        var result = [Label]()
        for label in recognized + accessible {
            let key = normalize(label.text)
            guard !key.isEmpty else { continue }
            if let index = locations[key]?.first(where: { label.canMerge(with: result[$0]) }) {
                if let role = label.actionRole, result[index].actionRole == nil {
                    let original = result[index]
                    result[index] = Label(label.text, original.rect, actionRole: role,
                                          isChecked: label.isChecked, isFocused: label.isFocused,
                                          semanticRole: label.semanticRole)
                    if label.rect != original.rect { result[index].controlBounds = label.rect }
                } else if label.isStaticText, result[index].actionRole == nil {
                    result[index] = label
                }
                continue
            }
            locations[key, default: []].append(result.count)
            result.append(label)
        }
        return result
    }

    private func canMerge(with other: Label) -> Bool {
        if actionRole != nil {
            guard other.actionRole == nil else { return false }
            return rect.contains(CGPoint(x: other.rect.midX, y: other.rect.midY))
        }
        return overlaps(other.rect)
    }

    private func overlaps(_ other: CGRect) -> Bool {
        let shared = rect.intersection(other)
        guard !shared.isNull else { return false }
        let smaller = min(rect.width * rect.height, other.width * other.height)
        return shared.width * shared.height > 0.15 * max(smaller, 1) ||
            other.contains(CGPoint(x: rect.midX, y: rect.midY)) ||
            rect.contains(CGPoint(x: other.midX, y: other.midY))
    }
}

public struct LabelIndex {
    private let entries: [(key: String, label: Label)]

    public init(_ labels: [Label]) {
        entries = labels.map { (normalize($0.text), $0) }
    }

    public enum Match: Equatable {
        case missing, ambiguous, found(Label)
    }

    public func match(_ text: String, allowSubstring: Bool) -> Match {
        let query = normalize(text)
        guard !query.isEmpty else { return .missing }
        var candidates = entries.filter { $0.key == query }
        if candidates.isEmpty && allowSubstring {
            candidates = entries.filter { $0.key.contains(query) }
        }
        guard let first = candidates.first else { return .missing }
        return candidates.count == 1 ? .found(first.label) : .ambiguous
    }
}
