import Foundation

/// 判断一段文字是什么。入库时跑一次，结果存成 `Clip.Kind`。
public enum Classifier {
    public static func kind(of raw: String) -> Clip.Kind {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ColorValue(text) != nil { return .color }
        if link(in: text) != nil { return .link }
        if isJSON(text) { return .json }
        if looksLikeCode(text) { return .code }
        return .text
    }

    /// 整段就是一个网址时返回它。
    public static func link(in text: String) -> URL? {
        guard text.count < 4_000, !text.contains(where: \.isWhitespace),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host(), host.contains(".") || host == "localhost"
        else { return nil }
        return url
    }

    static func isJSON(_ text: String) -> Bool {
        guard let first = text.first, first == "{" || first == "[", text.count >= 7, text.utf8.count < 400_000,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        else { return false }
        if let list = object as? [Any] { return !list.isEmpty }
        return !((object as? [String: Any])?.isEmpty ?? true)
    }

    static func looksLikeCode(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).prefix(60)
        guard lines.count >= 2 else { return false }
        if text.prefix(200).firstMatch(of: /(?i)^\s*(select|insert into|update|delete from|create table|with)\b\s+\S/) != nil { return true }
        let score = lines.reduce(0) { total, line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // 正则只看行首一小段：一行几万个连续字母数字会让回溯按平方变慢，卡死主线程。
            let head = String(trimmed.prefix(120))
            let ends = [";", "{", "}", ");", "},", "=>", "];"].contains { trimmed.hasSuffix($0) }
            let starts = head.firstMatch(of: /^(func|let|var|const|def|class|import|return|if|for|while|public|private|#include|<\/?[a-z]+|\/\/|@)\b/) != nil
            let calls = head.firstMatch(of: /[A-Za-z_]\w*\([^)]*\)|\w+\s*=\s*\S/) != nil
            return total + ((ends || starts) ? 2 : calls ? 1 : 0)
        }
        return Double(score) / Double(lines.count) >= 1
    }
}

/// `#RGB`、`#RRGGBB`、`#RRGGBBAA` 和 `rgb()`。
public struct ColorValue: Hashable, Sendable {
    public var red: Double, green: Double, blue: Double, alpha: Double

    public init?(_ text: String) {
        if let match = text.wholeMatch(of: /#([0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})/) {
            var hex = String(match.1)
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard let value = UInt64(hex, radix: 16) else { return nil }
            let hasAlpha = hex.count == 8
            let rgb = hasAlpha ? value >> 8 : value
            red = Double(rgb >> 16 & 255) / 255
            green = Double(rgb >> 8 & 255) / 255
            blue = Double(rgb & 255) / 255
            alpha = hasAlpha ? Double(value & 255) / 255 : 1
        } else if let match = text.wholeMatch(of: /rgba?\(\s*(\d{1,3})[\s,]+(\d{1,3})[\s,]+(\d{1,3})(?:[\s,\/]+([\d.]+))?\s*\)/),
                  let r = Double(match.1), let g = Double(match.2), let b = Double(match.3), max(r, g, b) <= 255 {
            (red, green, blue) = (r / 255, g / 255, b / 255)
            alpha = match.4.flatMap { Double($0) } ?? 1
        } else {
            return nil
        }
    }

    /// 相对亮度（WCAG）。
    public var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
