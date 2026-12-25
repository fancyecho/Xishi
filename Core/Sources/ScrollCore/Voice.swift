import Foundation
import NaturalLanguage

/// 一段文字该用什么口气排出来。只取决于内容，和来源无关。
public enum Voice: Hashable, Sendable {
    /// 四个字以内，当标题字排。
    case word
    /// 一句短话，按标点和词断成几行。
    case verse
    case hanProse
    case englishLine
    case englishProse
    case date
    /// 验证码、电话、单号、金额：读数字，不看字形。
    case figure
    case address
    case mail
    case command
    /// 路径、哈希、长标识：等宽小字，可以在任意处断开。
    case machine

    public static func of(_ raw: String) -> Voice {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let single = !text.contains("\n")
        if single {
            if text.wholeMatch(of: /\d{4}[-\/.年]\d{1,2}[-\/.月]\d{1,2}日?/) != nil { return .date }
            if text.count <= 32, text.wholeMatch(of: /[+¥$€£]?\s?[\d][\d\s.,:\-+()]*[\d)]?%?/) != nil { return .figure }
            if text.count <= 28, text.wholeMatch(of: /[A-Z]{0,5}[-#]?\d[\dA-Z\-]{7,}/) != nil { return .figure }
            if text.wholeMatch(of: /\S+@\S+\.\S+/) != nil { return .mail }
            if text.count <= 400, text.firstMatch(of: /^(\$\s+)?(npm|npx|pnpm|yarn|bun|deno|node|git|gh|cd|ls|rm|cp|mv|cat|mkdir|chmod|open|sudo|brew|docker|curl|wget|ssh|scp|swift|swiftc|xcodebuild|xcrun|codesign|python3?|pip3?|uv|make|cargo|go|kubectl|defaults|killall|kill|echo|export|source|zsh|bash|sh|tar|unzip|find|grep|sed|awk)\s+\S/) != nil { return .command }
            // 小写单词后面跟着参数或路径，也是命令。
            if text.count <= 400, text.firstMatch(of: /^[a-z][\w.\-]*\s+(--?[a-zA-Z]|~?\/|\.{1,2}\/)\S*/) != nil { return .command }
            if text.count <= 40, text.wholeMatch(of: /v?\d+(\.\d+)+([-.]\w+)?|[a-z-]+:\s?[\w#.%-]+;?|[A-Za-z_]\w*([._]\w+)*\([^)]*\)|--?[a-z][\w-]+/) != nil { return .command }
            if text.wholeMatch(of: /(~|\.{1,2})?\/[^\s]+(\/[^\n]*)?/) != nil { return .machine }
            if !text.contains(" "), text.count >= 20, text.allSatisfy(\.isASCII) { return .machine }
        }
        let width = Measure.ems(text)
        guard text.contains(where: \.isHan) else {
            if text.count <= 8, !text.contains(" ") { return .word }
            return single && text.count <= 72 ? .englishLine : .englishProse
        }
        if single, width <= 4.2 { return .word }
        if single, width <= 34, text.firstMatch(of: /[市区县].*[路街道巷弄].*\d/) != nil { return .address }
        return single && width <= 26 ? .verse : .hanProse
    }
}

extension Character {
    /// 汉字和全角标点，排版时占一个字宽。
    public var isHan: Bool {
        guard let value = unicodeScalars.first?.value else { return false }
        switch value {
        case 0x3000...0x303F, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF: return true
        case 0x2018, 0x2019, 0x201C, 0x201D, 0x2026, 0x2014: return false
        default: return false
        }
    }
}

enum Measure {
    /// 大约占几个汉字宽。阈值必须按宽度算，不能按字符数：一个汉字约等于两个字母。
    static func ems(_ text: some StringProtocol) -> Double { text.reduce(0) { $0 + ($1.isHan ? 1 : 0.52) } }
}

/// 短句断行：先断在标点，再断在词的边界；地址优先断在“区”“路”。
enum LineBreaker {
    static func verse(_ text: String, maxEms: Double = 8.2, address: Bool = false) -> [String] {
        var phrases: [String] = []
        for phrase in phrasesByPunctuation(text) {
            if let last = phrases.last, Measure.ems(last) <= 2.2 { phrases[phrases.count - 1] += phrase } else { phrases.append(phrase) }
        }
        return phrases.flatMap { split($0, maxEms: maxEms, address: address) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static let stops = Set("，。；！？、：,;!?_")

    private static func phrasesByPunctuation(_ text: String) -> [String] {
        var phrases: [String] = [], current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if stops.contains(character), let next, !stops.contains(next), !(character.isASCII && next.isNumber) {
                phrases.append(current)
                current = ""
            }
        }
        if !current.isEmpty { phrases.append(current) }
        return phrases
    }

    private static func split(_ text: String, maxEms: Double, address: Bool) -> [String] {
        let whole = Measure.ems(text)
        guard whole <= maxEms else {
            let words = address ? addressParts(text) : self.words(in: text)
            var best: (cost: Double, head: String, tail: String)?
            var head = ""
            for index in words.indices.dropLast() {
                head += words[index]
                let tail = String(text.dropFirst(head.count))
                guard let first = tail.trimmingCharacters(in: .whitespaces).first, !"号楼室，。！？、；：）」”%".contains(first) else { continue }
                // 两个单字挨着，多半是分词没把握，尽量别断在这里。
                let unsure = !address && words[index].count == 1 && words[index + 1].count == 1 && words[index].first?.isHan == true
                // 一样匀的时候，短句让后一行长，地址让前一行长（“上海市长宁区”比“上海市”完整）。
                let lean = Measure.ems(head) * (address ? -0.01 : 0.01)
                let cost = max(Measure.ems(head), Measure.ems(tail)) + lean + (unsure ? 2.6 : 0)
                if cost < best?.cost ?? .infinity { best = (cost, head, tail) }
            }
            guard let best, best.cost < whole * 0.78 else { return [text] }
            return split(best.head, maxEms: maxEms, address: address) + split(best.tail, maxEms: maxEms, address: address)
        }
        return [text]
    }

    private static func addressParts(_ text: String) -> [String] {
        var parts: [String] = [], current = ""
        for character in text {
            current.append(character)
            if "省市区县镇路街道巷弄号".contains(character) { parts.append(current); current = "" }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    static func words(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var words: [String] = [], cursor = text.startIndex
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            // 词之间的标点和空格并给前一个词。
            if cursor < range.lowerBound {
                let gap = String(text[cursor..<range.lowerBound])
                if words.isEmpty { words.append(gap) } else { words[words.count - 1] += gap }
            }
            // “SF1392…”这类字母接数字的单号不能拆开。
            if let last = words.last?.last, last.isASCII, last.isLetter || last.isNumber, let first = text[range].first, first.isASCII, first.isLetter || first.isNumber {
                words[words.count - 1] += text[range]
            } else {
                words.append(String(text[range]))
            }
            cursor = range.upperBound
            return true
        }
        if cursor < text.endIndex {
            if words.isEmpty { words.append(String(text[cursor...])) } else { words[words.count - 1] += text[cursor...] }
        }
        return words
    }
}

/// 保留键的原始顺序，把短小的内层收在一行里。
enum JSONLayout {
    indirect enum Node {
        case scalar(String), object([(String, Node)]), array([Node])

        var compact: String {
            switch self {
            case .scalar(let text): text
            case .object(let pairs): "{" + pairs.map { "\($0.0): \($0.1.compact)" }.joined(separator: ", ") + "}"
            case .array(let nodes): "[" + nodes.map(\.compact).joined(separator: ", ") + "]"
            }
        }
    }

    static func pretty(_ text: String, inlineLimit: Int = 40) -> String? {
        var parser = Parser(characters: Array(text))
        guard let node = parser.value(depth: 0) else { return nil }
        return lines(node, indent: "", inlineLimit: inlineLimit, isRoot: true).joined(separator: "\n")
    }

    private static func lines(_ node: Node, indent: String, inlineLimit: Int, isRoot: Bool = false) -> [String] {
        let compact = node.compact
        if !isRoot, compact.count <= inlineLimit { return [compact] }
        let inner = indent + "  "
        func block(_ open: String, _ close: String, _ entries: [(String, Node)]) -> [String] {
            var result = [open]
            for (index, entry) in entries.enumerated() {
                var child = lines(entry.1, indent: inner, inlineLimit: inlineLimit)
                child[0] = inner + entry.0 + child[0]
                if index < entries.count - 1 { child[child.count - 1] += "," }
                result += child
            }
            return result + [indent + close]
        }
        switch node {
        case .scalar(let text): return [text]
        case .object(let pairs): return block("{", "}", pairs.map { ("\($0.0): ", $0.1) })
        case .array(let nodes): return block("[", "]", nodes.map { ("", $0) })
        }
    }

    private struct Parser {
        let characters: [Character]
        var position = 0

        mutating func skipSpace() { while position < characters.count, characters[position].isWhitespace { position += 1 } }

        mutating func value(depth: Int) -> Node? {
            skipSpace()
            guard position < characters.count, depth < 64 else { return nil }
            switch characters[position] {
            case "{":
                position += 1
                var pairs: [(String, Node)] = []
                while true {
                    skipSpace()
                    guard position < characters.count else { return nil }
                    if characters[position] == "}" { position += 1; return .object(pairs) }
                    if characters[position] == "," { position += 1; continue }
                    guard characters[position] == "\"" else { return nil }
                    let key = string()
                    skipSpace()
                    guard position < characters.count, characters[position] == ":" else { return nil }
                    position += 1
                    guard let node = value(depth: depth + 1) else { return nil }
                    pairs.append((key, node))
                }
            case "[":
                position += 1
                var nodes: [Node] = []
                while true {
                    skipSpace()
                    guard position < characters.count else { return nil }
                    if characters[position] == "]" { position += 1; return .array(nodes) }
                    if characters[position] == "," { position += 1; continue }
                    guard let node = value(depth: depth + 1) else { return nil }
                    nodes.append(node)
                }
            case "\"": return .scalar(string())
            default:
                let start = position
                while position < characters.count, !",]}".contains(characters[position]), !characters[position].isWhitespace { position += 1 }
                return position > start ? .scalar(String(characters[start..<position])) : nil
            }
        }

        mutating func string() -> String {
            let start = position
            position += 1
            while position < characters.count, characters[position] != "\"" { position += characters[position] == "\\" ? 2 : 1 }
            position = min(position + 1, characters.count)
            return String(characters[start..<position])
        }
    }
}
