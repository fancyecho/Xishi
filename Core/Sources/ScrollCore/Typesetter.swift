import AppKit
import CoreText

/// 按内容的性质决定字体、字号和断行。
public enum Typesetter {
    /// 带这个属性的字用次要色，颜色到画的时候才定，这样反色不用重排。
    static let softKey = NSAttributedString.Key("changjuan.soft")
    static let maxRowHeight: CGFloat = 238

    // MARK: 字体

    enum Face {
        static func song(_ size: CGFloat) -> CTFont { CTFontCreateWithName("STSongti-SC-Regular" as CFString, size, nil) }
        static func serif(_ size: CGFloat) -> CTFont {
            let base = NSFont.systemFont(ofSize: size)
            return (base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base) as CTFont
        }
        static func sans(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CTFont { NSFont.systemFont(ofSize: size, weight: weight) as CTFont }
        static func figures(_ size: CGFloat) -> CTFont { NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular) as CTFont }
        static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CTFont { NSFont.monospacedSystemFont(ofSize: size, weight: weight) as CTFont }
    }

    private static func attributes(_ font: CTFont, soft: Bool = false) -> [NSAttributedString.Key: Any] {
        var result: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        if soft { result[softKey] = true }
        return result
    }

    /// 宋体排中文，New York 排西文，分开指定。
    ///
    /// 不能只用 New York 等系统回退到宋体：在 macOS 27.3 上每个中文逗号、句号后会多出半个字的空。
    public static func display(_ text: String, size: CGFloat) -> NSAttributedString {
        let song = Face.song(size), serif = Face.serif(size)
        let result = NSMutableAttributedString(), characters = Array(text)
        for (index, character) in characters.enumerated() {
            let han = character.isHan || "“”‘’…—".contains(character)
            var style = attributes(han ? song : serif)
            // 大字里全角标点的半个空格太显眼，压掉三成。
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if let next, "，。、；：！？）」』》".contains(character) { style[.init(kCTKernAttributeName as String)] = -size * ("！？".contains(next) ? 0.4 : 0.3) }
            // 宋体的叹号、问号画在字格正中，前面也要收。
            else if let next, "！？（「『《".contains(next) { style[.init(kCTKernAttributeName as String)] = -size * 0.24 }
            result.append(NSAttributedString(string: String(character), attributes: style))
        }
        return result
    }

    // MARK: 一行里的样子

    public static func row(_ clip: Clip) -> Typeset? {
        switch clip.kind {
        case .image, .color: return nil
        case .code: return code(clip.text, maxLines: 10, maxColumns: 60)
        case .json: return code(JSONLayout.pretty(clip.text) ?? clip.text, maxLines: 10, maxColumns: 56, dimKeys: true)
        case .link: return link(clip)
        case .file: return file(clip)
        case .text: return text(clip.text.trimmingCharacters(in: .whitespacesAndNewlines), total: clip.characterCount)
        }
    }

    /// 小卡片里的样子。每类内容把最认得出它的那部分放大，其余退后。
    public static func card(_ clip: Clip) -> Typeset? {
        switch clip.kind {
        case .image, .color: return nil
        case .code: return code(clip.text, maxLines: 9, maxColumns: 50, size: 10.5, leading: 17)
        case .json: return code(JSONLayout.pretty(clip.text) ?? clip.text, maxLines: 9, maxColumns: 48, size: 10.5, leading: 17, dimKeys: true)
        case .link: return linkCard(clip)
        case .file: return fileCard(clip)
        case .text:
            let text = clip.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if table(text) != nil { return row(clip) }
            switch Voice.of(text) {
            case .command: return commandCard(text)
            case .machine: return text.hasPrefix("/") || text.hasPrefix("~") ? pathCard(text) : mono(wrapMachine(text, columns: 26), size: 13, leading: 21, limit: 7)
            case .hanProse, .englishProse,
                 .englishLine where text.count > 44:
                // 空行在小卡片里太占地方，收成一行。
                let tight = text.replacing(/\n\s*\n+/, with: "\n"), han = text.contains(where: \.isHan), ems = Measure.ems(tight)
                if han {
                    let base = min(max((ems / 5.2).rounded(.up), 13), 19)
                    let columns = tight.contains("\n") ? base : (0..<4).map { base + Double($0) }.min { a, b in
                        func cost(_ c: Double) -> Double { let tail = (ems * 1.02 / c).truncatingRemainder(dividingBy: 1); return abs(tail - 0.66) + (c - base) * 0.06 }
                        return cost(a) < cost(b)
                    } ?? base
                    return paragraph(tight, total: clip.characterCount - text.count + tight.count, font: Face.sans(13.5), strong: Face.sans(13.5, .semibold), size: 13.5, leading: 22, width: columns * 13.5 + 1, justified: true, day: 1, piece: 1.9, maxLines: 7)
                }
                return paragraph(tight, total: clip.characterCount - text.count + tight.count, font: Face.sans(13.5), strong: Face.sans(13.5, .semibold), size: 13.5, leading: 20.5, width: min(max(Double(tight.count) * 1.5, 190), 268), justified: false, day: 1, piece: 1.9, maxLines: 7)
            default: return row(clip)
            }
        }
    }

    /// 半张卡片里最多排多大。
    static let stripRoom = CGSize(width: 236, height: 60)

    /// 半张卡片里的样子：一眼能认出来的短内容，一行，最多两行。
    /// 长的、排进去会变得太小的返回空，照旧用整张。
    public static func strip(_ clip: Clip) -> Typeset? {
        guard clip.characterCount <= 160, let set = stripLines(clip), !set.isTruncated, set.width <= stripRoom.width, set.height <= stripRoom.height else { return nil }
        return set
    }

    private static func stripLines(_ clip: Clip) -> Typeset? {
        if clip.kind == .link { return linkCard(clip) }
        let text = clip.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clip.kind == .text, !text.isEmpty, !text.contains("\n"), table(text) == nil else { return nil }
        func line(_ font: CTFont, _ size: CGFloat, piece: CGFloat) -> Typeset { stack([NSAttributedString(string: text, attributes: attributes(font))], size: size, leading: size * 1.4, day: 1, piece: piece) }
        switch Voice.of(text) {
        case .word: return stack([display(text, size: 34)], size: 34, leading: 42, day: 1, piece: 3.2)
        case .date: return line(Face.serif(25), 25, piece: 2.6)
        case .figure: return line(Face.figures(22), 22, piece: 2.2)
        case .mail: return line(Face.sans(16), 16, piece: 2)
        case .verse, .address:
            let address = Voice.of(text) == .address, size: CGFloat = Measure.ems(text) <= 9 ? 23 : 18.5
            // 一行放得下就一行，放不下再断成两行。
            let lines = Measure.ems(text) * Double(size) <= Double(stripRoom.width) ? [text] : LineBreaker.verse(text, maxEms: Double(stripRoom.width / size) - 0.4, address: address)
            return lines.count > 2 ? nil : stack(lines.map { display($0, size: size) }, size: size, leading: size * 1.42, day: 1, piece: 2.6)
        case .englishLine: return balanced(text, font: Face.serif(19), size: 19, leading: 26, width: 220, day: 1, piece: 2.4)
        case .command:
            let short = text.replacing(/\/Users\/[^\/\s]+/, with: "~"), size: CGFloat = short.count <= 16 ? 18 : 14.5
            return mono(wrapWords(short, columns: size > 15 ? 20 : 26), size: size, leading: size * 1.5, limit: 2)
        case .machine: return text.hasPrefix("/") || text.hasPrefix("~") ? pathCard(text) : mono(wrapMachine(text, columns: 28), size: 13, leading: 21, limit: 2)
        case .hanProse, .englishProse: return nil
        }
    }

    private static func mono(_ lines: [String], size: CGFloat, leading: CGFloat, limit: Int) -> Typeset {
        var set = stack(lines.prefix(limit).map { NSAttributedString(string: $0, attributes: attributes(Face.mono(size))) }, size: size, leading: leading, day: 1, piece: 1.9)
        set.isTruncated = lines.count > limit
        return set
    }

    /// 命令：等宽字，断在空格和斜杠；路径里最后一段最要紧，前面的退后。
    private static func commandCard(_ raw: String) -> Typeset {
        // 自己的个人文件夹写成 ~，省下的地方留给真正有用的部分。
        let text = raw.replacing(/\/Users\/[^\/\s]+/, with: "~")
        if text.count > 16, text.count <= 28, !text.contains("/") { return mono(wrapWords(text, columns: 15), size: 18, leading: 28, limit: 3) }
        if text.count <= 16 { return mono(wrapWords(text, columns: 12), size: 21, leading: 32, limit: 3) }
        let columns = text.count <= 60 ? 24 : 31, size: CGFloat = text.count <= 60 ? 14.5 : 12.5, regular = attributes(Face.mono(size))
        var lines: [String] = []
        for word in text.split(separator: " ").map(String.init) {
            if let last = lines.last, last.count + word.count + 1 <= columns { lines[lines.count - 1] = last + " " + word; continue }
            let pieces = word.count > columns ? wrapMachine(word, columns: columns) : [word]
            // 长路径从命令后面接着排，不必另起一行。
            if let last = lines.last, let first = pieces.first, last.count + first.count + 1 <= columns { lines[lines.count - 1] = last + " " + first; lines += pieces.dropFirst() } else { lines += pieces }
        }
        let limit = size > 14 ? 5 : 6, tail = text.contains("/") ? text.split(separator: "/").last.map(String.init) : nil
        let styled = lines.prefix(limit).map { line -> NSAttributedString in
            let result = NSMutableAttributedString(string: line, attributes: regular)
            if let slash = line.firstIndex(of: "/") {
                result.addAttribute(softKey, value: true, range: NSRange(slash..<line.endIndex, in: line))
                if let tail, let range = line.range(of: tail, options: .backwards) { result.removeAttribute(softKey, range: NSRange(range, in: line)) }
            }
            return result
        }
        var set = stack(styled, size: size, leading: size * 1.62, day: 1, piece: 1.9)
        set.isTruncated = lines.count > limit
        return set
    }

    /// 上面一行小字交代在哪，下面大字是它自己。
    private static func tiered(_ above: [String], _ title: [NSAttributedString], size: CGFloat, leading: CGFloat) -> Typeset {
        let small: CGFloat = 12, step: CGFloat = 18
        var set = stack(title, size: size, leading: leading, day: 1, piece: 1.8, top: above.isEmpty ? 0 : CGFloat(above.count) * step + 6)
        for (index, line) in above.enumerated() {
            let made = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes(Face.sans(small), soft: true)))
            set.lines.insert(.init(line: made, text: line, baseline: small * 0.86 + CGFloat(index) * step), at: index)
            set.width = max(set.width, CTLineGetTypographicBounds(made, nil, nil, nil).rounded(.up))
        }
        return set
    }

    private static func pathCard(_ text: String) -> Typeset {
        let home = text.replacing(/^\/Users\/[^\/]+/, with: "~"), parts = home.split(separator: "/").map(String.init)
        let name = parts.last ?? home, parent = parts.dropLast().joined(separator: "/")
        let above = wrapMachine((home.hasPrefix("/") ? "/" : "") + parent, columns: 34)
        return tiered(above.count > 3 ? [above[0], "…"] + above.suffix(1) : above, title(name), size: 21, leading: 29)
    }

    private static func linkCard(_ clip: Clip) -> Typeset {
        guard let url = Classifier.link(in: clip.text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return row(clip) ?? text(clip.text, total: clip.characterCount) }
        let host = (url.host() ?? "").replacing(/^www\./, with: ""), parts = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        // 地址里最后一段往往就是文章名、仓库名；一长串编号就算了，显示网站名。
        var name = clip.title.flatMap { $0.isEmpty ? nil : $0 }
        if name == nil, let last = parts.last, last.count <= 44, last.contains(where: \.isLetter), last.filter(\.isNumber).count * 2 < last.count {
            name = last.replacing(/\.(html?|php|aspx?)$/, with: "").replacing(/[-_]+/, with: " ")
        }
        guard let name else { return tiered(Array(wrapMachine(parts.isEmpty ? "" : "/" + parts.joined(separator: "/"), columns: 34).prefix(2)), title(host), size: 21, leading: 29) }
        let above = wrapMachine(([host] + parts.dropLast()).joined(separator: "/"), columns: 34)
        return tiered(Array(above.prefix(2)), title(name), size: 21, leading: 29)
    }

    /// 没有预览图的文件：名字排清楚。几个文件就列出来。
    private static func fileCard(_ clip: Clip) -> Typeset {
        let names = clip.text.split(separator: "\n").map(String.init)
        guard names.count > 1 else { return stack(title(names.first ?? "").prefix(3).map { $0 }, size: 17, leading: 25, day: 1, piece: 1.8) }
        func short(_ name: String) -> String { name.count > 24 ? name.prefix(13) + "…" + name.suffix(10) : name }
        let more = names.count > 6 ? ["另外 \(names.count - 5) 个"] : [], shown = names.prefix(more.isEmpty ? 6 : 5).map(short) + more
        return stack(shown.enumerated().map { NSAttributedString(string: $0.element, attributes: attributes(Face.sans(13), soft: $0.offset >= 5 && !more.isEmpty)) }, size: 13, leading: 22, day: 1, piece: 1.9)
    }

    /// 标题级的名字：系统字体中等字重，按词断行，中英文都稳。
    private static func title(_ name: String) -> [NSAttributedString] {
        let lines = LineBreaker.balance(name, maxEms: 10.5)
        let size: CGFloat = lines.count > 2 ? 17 : 21
        return lines.prefix(3).map { NSAttributedString(string: $0, attributes: attributes(Face.sans(size, .medium))) }
    }

    static func text(_ text: String, total: Int) -> Typeset {
        if let table = table(text) { return table }
        switch Voice.of(text) {
        case .word: return stack([display(text, size: 56)], size: 56, leading: 70, day: 0.5, piece: 2)
        case .verse: return stack(LineBreaker.verse(text).map { display($0, size: 30) }, size: 30, leading: 42, day: 0.6, piece: 1.9)
        case .address: return stack(LineBreaker.verse(text, address: true).map { display($0, size: 30) }, size: 30, leading: 42, day: 0.6, piece: 1.9)
        case .date: return stack([NSAttributedString(string: text, attributes: attributes(Face.serif(36)))], size: 36, leading: 42, day: 0.56, piece: 1.9)
        case .figure: return stack([NSAttributedString(string: text, attributes: attributes(Face.figures(28)))], size: 28, leading: 42, day: 0.68, piece: 1.6)
        case .mail: return stack([NSAttributedString(string: text, attributes: attributes(Face.sans(20)))], size: 20, leading: 28, day: 0.76, piece: 1.6)
        case .command:
            let lines = wrapWords(text, columns: 16)
            return stack(lines.prefix(5).map { NSAttributedString(string: $0, attributes: attributes(Face.mono(24))) }, size: 24, leading: 42, day: 0.62, piece: 1.9)
        case .machine:
            let lines = wrapMachine(text, columns: 30)
            var set = stack(lines.prefix(7).map { NSAttributedString(string: $0, attributes: attributes(Face.mono(15))) }, size: 15, leading: 26, day: 0.8, piece: 1.7)
            set.isTruncated = lines.count > 7
            return set
        case .englishLine: return balanced(text, font: Face.serif(26), size: 26, leading: 35, width: 236, day: 0.64, piece: 1.9)
        case .englishProse:
            let width = min(max((Double(text.count) / 4.6).rounded(.up) * 8.2, 200), 430)
            return paragraph(text, total: total, font: Face.serif(17), size: 17, leading: 28, width: width, justified: false, day: 0.78, piece: 1.7)
        case .hanProse:
            let ems = Measure.ems(text)
            let base = Int(min(max((ems / 6.4).rounded(.up), 12), 26))
            return hanParagraph(text, total: total, columns: base)
        }
    }

    // MARK: “一件”里的全文

    /// 全文，宽度放宽，可以上下滚。短内容直接放大“一行”里的样子，不走这里。
    public static func piece(_ clip: Clip, fullText: String, maxWidth: CGFloat) -> Typeset? {
        let text = String(fullText.trimmingCharacters(in: .newlines).prefix(60_000))
        switch clip.kind {
        case .code: return code(text, maxLines: 1_500, maxColumns: Int(maxWidth / 9.1), size: 15, leading: 25)
        case .json: return code(JSONLayout.pretty(text) ?? text, maxLines: 1_500, maxColumns: Int(maxWidth / 9.1), size: 15, leading: 25, dimKeys: true)
        case .text:
            let han = text.contains(where: \.isHan)
            let size: CGFloat = han ? 20 : 21, width = min(maxWidth, han ? size * 34 : 700)
            return paragraph(text, total: text.count, font: han ? Face.sans(size) : Face.serif(size), size: size, leading: 35, width: width, justified: han, day: 0.5, piece: 1, maxLines: 2_000)
        default: return nil
        }
    }

    // MARK: 排法

    /// 汉字的墨迹比基线低一点。地平线对齐的是看得见的字底，不是西文基线。
    private static func drop(of line: CTLine, size: CGFloat) -> CGFloat {
        let text = CTLineGetGlyphRuns(line) as! [CTRun]
        let hasHan = text.contains { run in
            let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
            let name = CTFontCopyPostScriptName(font) as String
            return name.contains("Songti") || name.contains("PingFang")
        }
        return hasHan ? size * 0.1 : 0
    }

    private static func stack(_ texts: [NSAttributedString], size: CGFloat, leading: CGFloat, day: CGFloat, piece: CGFloat, top: CGFloat = 0) -> Typeset {
        let lines = texts.map { CTLineCreateWithAttributedString($0) }
        let first = top + size * 0.86
        var set = Typeset(lines: [], width: 1, height: 1, dayScale: day, pieceScale: piece)
        for (index, line) in lines.enumerated() {
            set.lines.append(.init(line: line, text: texts[index].string, baseline: first + CGFloat(index) * leading))
            set.width = max(set.width, CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
        }
        if let last = set.lines.last { set.height = last.baseline + drop(of: last.line, size: size) }
        set.width = set.width.rounded(.up)
        return set
    }

    /// 英文短句：行数不变的前提下收窄，让各行长度接近。
    private static func balanced(_ text: String, font: CTFont, size: CGFloat, leading: CGFloat, width: CGFloat, day: CGFloat, piece: CGFloat) -> Typeset {
        let string = NSAttributedString(string: text, attributes: attributes(font))
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let count = breaks(typesetter, length: string.length, width: width).count
        var narrow = width
        while narrow > 60, breaks(typesetter, length: string.length, width: narrow - 4).count == count { narrow -= 4 }
        let texts = breaks(typesetter, length: string.length, width: narrow).map { string.attributedSubstring(from: $0) }
        return stack(texts, size: size, leading: leading, day: day, piece: piece)
    }

    private static func breaks(_ typesetter: CTTypesetter, length: Int, width: CGFloat, limit: Int = .max) -> [NSRange] {
        var ranges: [NSRange] = [], start = 0
        while start < length, ranges.count < limit {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            ranges.append(NSRange(location: start, length: count))
            start += count
        }
        return ranges
    }

    /// 中文长段：试几种栏宽，挑字距最匀、末行不留孤字的。
    private static func hanParagraph(_ text: String, total: Int, columns: Int) -> Typeset {
        let size: CGFloat = 16
        let string = NSAttributedString(string: text, attributes: attributes(Face.sans(size)))
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var best = columns, lowest = Double.infinity
        for candidate in columns...columns + 4 {
            let width = CGFloat(candidate) * size + 1
            let ranges = breaks(typesetter, length: string.length, width: width, limit: 9)
            var loose = 0.0
            for range in ranges.dropLast() {
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
                loose += Double(max(0, width - CTLineGetTypographicBounds(line, nil, nil, nil)) / width)
            }
            var tail = 0.62
            if let last = ranges.last, ranges.count < 9 {
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: last.location, length: last.length))
                tail = CTLineGetTypographicBounds(line, nil, nil, nil) / Double(width)
            }
            let cost = abs(tail - 0.62) * 0.8 + loose * 1.6 + Double(candidate - columns) * 0.05
            if cost < lowest { (lowest, best) = (cost, candidate) }
        }
        return paragraph(text, total: total, font: Face.sans(size), size: size, leading: 28, width: CGFloat(best) * size + 1, justified: true, day: 0.8, piece: 1.75)
    }

    private static func paragraph(_ text: String, total: Int, font: CTFont, strong: CTFont? = nil, size: CGFloat, leading: CGFloat, width: CGFloat, justified: Bool,
                                  day: CGFloat, piece: CGFloat, maxLines: Int = 8) -> Typeset {
        let style = attributes(font), string = NSMutableAttributedString(string: text, attributes: style)
        if let strong {
            // “# 标题”“【小标题】”“**重点**”这样的行加粗，一眼看出层次。
            for match in text.matches(of: /(?m)^[ \t]*(#{1,6}[ \t]+.+|【[^】\n]{1,20}】[^\n]{0,4}|\*\*[^*\n]+\*\*[：:]?)[ \t]*$/) {
                let range: Range<String.Index> = match.range
                string.addAttribute(.init(kCTFontAttributeName as String), value: strong, range: NSRange(range, in: text))
            }
        }
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let ranges = breaks(typesetter, length: string.length, width: width, limit: maxLines + 1)
        let source = text as NSString
        var set = Typeset(lines: [], width: 1, height: 1, dayScale: day, pieceScale: piece)
        set.isTruncated = ranges.count > maxLines || total > text.count
        for (index, range) in ranges.prefix(maxLines).enumerated() {
            var line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
            var content = source.substring(with: range)
            let isLast = index == min(ranges.count, maxLines) - 1
            let endsParagraph = content.last?.isNewline == true || NSMaxRange(range) >= string.length
            if isLast, set.isTruncated {
                let kept = String(content.trimmingCharacters(in: .whitespacesAndNewlines).dropLast(2))
                content = kept + "……"
                line = CTLineCreateWithAttributedString(NSAttributedString(string: content, attributes: style))
            } else if justified, !endsParagraph, CTLineGetTypographicBounds(line, nil, nil, nil) > Double(width) * 0.93 {
                // 差得不多才拉齐。后面跟着长单词时这一行会短一大截，硬拉会把字扯开。
                line = CTLineCreateJustifiedLine(line, 1, Double(width)) ?? line
            }
            set.lines.append(.init(line: line, text: content, baseline: size * 0.86 + CGFloat(index) * leading))
            set.width = max(set.width, CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
        }
        if let last = set.lines.last { set.height = last.baseline + drop(of: last.line, size: size) }
        set.width = min(set.width.rounded(.up), width.rounded(.up))
        return set
    }

    // MARK: 代码

    nonisolated(unsafe) private static let keywords = /\b(func|let|var|const|function|class|struct|enum|actor|protocol|interface|extends|import|from|export|default|return|if|else|guard|switch|case|for|while|do|in|of|try|catch|throws?|async|await|new|public|private|static|def|elif|lambda|with|as|None|True|False|self|nil|null|true|false|select|where|group|order|by|join|on|insert|into|update|delete|create|table|and|or|not|desc|asc|limit|interval)\b/

    private static func code(_ text: String, maxLines: Int, maxColumns: Int, size: CGFloat = 12.5, leading: CGFloat = 21, dimKeys: Bool = false) -> Typeset {
        var rows = text.replacing("\t", with: "    ").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while rows.last?.allSatisfy(\.isWhitespace) == true { rows.removeLast() }
        while rows.first?.allSatisfy(\.isWhitespace) == true { rows.removeFirst() }
        let indent = rows.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        let truncated = rows.count > maxLines
        let regular = attributes(Face.mono(size)), bold = Face.mono(size, .semibold)
        let texts = rows.prefix(maxLines).map { row -> NSAttributedString in
            var line = String(row.dropFirst(min(indent, row.prefix { $0 == " " }.count)))
            if line.count > maxColumns { line = line.prefix(maxColumns - 1) + "…" }
            let result = NSMutableAttributedString(string: line, attributes: regular)
            let whole = NSRange(location: 0, length: result.length)
            if line.trimmingCharacters(in: .whitespaces).firstMatch(of: /^(\/\/|#(?!include)|--|\/?\*)/) != nil {
                result.addAttribute(softKey, value: true, range: whole)
            } else if dimKeys {
                if let match = line.firstMatch(of: /^\s*"[^"]*":/) {
                    let range: Range<String.Index> = match.range
                    result.addAttribute(softKey, value: true, range: NSRange(range, in: line))
                }
            } else {
                for match in line.matches(of: keywords) {
                    let range: Range<String.Index> = match.range
                    result.addAttribute(.init(kCTFontAttributeName as String), value: bold, range: NSRange(range, in: line))
                }
            }
            return result
        }
        var set = stack(texts.isEmpty ? [NSAttributedString(string: " ", attributes: regular)] : texts, size: size, leading: leading,
                        day: min(max(118 / (CGFloat(min(rows.count, maxLines)) * leading), 0.6), 0.86), piece: 1.7)
        set.isTruncated = truncated
        return set
    }

    // MARK: 表格

    /// 从表格软件或网页复制来的内容用制表符分栏；每栏按最宽的一格对齐，表头退后一点。
    private static func table(_ text: String) -> Typeset? {
        let rows = text.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
        guard rows.count >= 2, let columns = rows.first?.count, columns >= 2, rows.prefix(12).allSatisfy({ $0.count == columns }) else { return nil }
        let size: CGFloat = 14, leading: CGFloat = 26, shown = Array(rows.prefix(8)), used = min(columns, 6)
        var set = Typeset(lines: [], width: 1, height: 1, dayScale: 0.82, pieceScale: 1.7)
        var x: CGFloat = 0
        for column in 0..<used {
            var widest: CGFloat = 0
            for (index, row) in shown.enumerated() {
                let cell = row[column].count > 14 ? row[column].prefix(13) + "…" : row[column]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: cell, attributes: attributes(Face.figures(size), soft: index == 0)))
                widest = max(widest, CTLineGetTypographicBounds(line, nil, nil, nil))
                set.lines.append(.init(line: line, text: cell, x: x, baseline: size * 0.86 + CGFloat(index) * leading))
            }
            set.width = x + widest
            x += widest + 26
        }
        set.width = set.width.rounded(.up)
        set.height = size * 0.96 + CGFloat(shown.count - 1) * leading
        set.isTruncated = rows.count > shown.count || columns > used
        return set
    }

    // MARK: 链接和文件

    private static func link(_ clip: Clip) -> Typeset {
        guard let url = Classifier.link(in: clip.text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return text(clip.text, total: clip.characterCount) }
        let host = (url.host() ?? "").replacing(/^www\./, with: "")
        var path = url.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        if let query = url.query(percentEncoded: false), !query.isEmpty { path += "?" + query }
        let title = clip.title.flatMap { $0.isEmpty ? nil : $0 }
        let head = LineBreaker.balance(title ?? host, maxEms: 9.500).prefix(3)

        var set = stack(head.map { display($0, size: 30) }, size: 30, leading: 40, day: 0.7, piece: 1.8)
        var baseline = set.lines.last?.baseline ?? 0
        func add(_ string: String, _ font: CTFont, soft: Bool, gap: CGFloat) {
            baseline += gap
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes(font, soft: soft)))
            set.lines.append(.init(line: line, text: string, baseline: baseline))
            set.width = max(set.width, CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up))
        }
        if title != nil { add(host, Face.sans(13, .medium), soft: false, gap: 28) }
        for (index, part) in wrapMachine(path, columns: 34).prefix(3).enumerated() { add(part, Face.sans(13), soft: true, gap: index == 0 ? (title == nil ? 28 : 20) : 20) }
        set.height = baseline + (set.lines.count == head.count ? 3 : 0)
        return set
    }

    private static func file(_ clip: Clip) -> Typeset {
        let names = clip.text.split(separator: "\n").map(String.init)
        let name = names.first ?? ""
        let lines = LineBreaker.balance(name, maxEms: 8.500)
        var set = stack(lines.prefix(3).map { display($0, size: 28) }, size: 28, leading: 38, day: 0.6, piece: 1.7, top: 48)
        set.pageIcon = .init(isFolder: !name.contains("."))
        return set
    }

    // MARK: 折行小工具

    static func wrapWords(_ text: String, columns: Int) -> [String] {
        var lines: [String] = []
        for word in text.split(separator: " ").map(String.init) {
            if let last = lines.last, last.count + word.count + 1 <= columns { lines[lines.count - 1] = last + " " + word } else { lines.append(word) }
        }
        return lines
    }

    /// 路径断在斜杠前，其他长串到宽度就断。
    static func wrapMachine(_ text: String, columns: Int) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts: [String] = [], current = ""
        for character in text {
            if "/&?".contains(character), !current.isEmpty { parts.append(current); current = "" }
            current.append(character)
        }
        if !current.isEmpty { parts.append(current) }
        var lines: [String] = []
        for part in parts {
            var rest = Substring(part)
            if let last = lines.last, last.count + rest.count <= columns { lines[lines.count - 1] += rest; continue }
            while rest.count > columns { lines.append(String(rest.prefix(columns))); rest = rest.dropFirst(columns) }
            if !rest.isEmpty { lines.append(String(rest)) }
        }
        return lines
    }
}

extension LineBreaker {
    /// 标题和文件名：含中文按短句断，纯西文按单词断。
    static func balance(_ text: String, maxEms: Double) -> [String] {
        if text.contains(where: \.isHan) { return verse(text, maxEms: maxEms) }
        let columns = Int(maxEms / 0.5)
        let marked = text.replacing(/([_\-.])/, with: { "\($0.1)\u{200B}" })
        var lines: [String] = []
        for word in marked.split(whereSeparator: { $0 == " " || $0 == "\u{200B}" }) {
            let joined = lines.last.map { last in ("_-.".contains(last.last ?? " ") ? last : last + " ") + word }
            if let joined, joined.count <= columns { lines[lines.count - 1] = joined } else { lines.append(String(word)) }
        }
        return lines.isEmpty ? [text] : lines
    }
}
