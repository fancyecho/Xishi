import AppKit
import ScrollCore

/// 卷面和墨。界面自己只有这两种角色，其余颜色都来自内容。
struct Theme: Equatable {
    var isDark: Bool
    var plain: Palette
    var selected: Palette
    /// 深色外观里，没选中的浅色图片压暗多少，免得一排白截图刺眼。
    var pictureDim: CGFloat
    var hairline: CGColor
    var edgeLight: CGColor
    var edgeDark: CGColor

    static let light = Theme(
        isDark: false,
        plain: Palette(surface: 0xD6E2E4, ink: 0x0F2127, soft: 0x40555C),
        selected: Palette(surface: 0x13303A, ink: 0xF0F6F7, soft: 0xAFC4CA),
        pictureDim: 0,
        hairline: Palette.color(0x0F2127, alpha: 0.16),
        edgeLight: CGColor(gray: 1, alpha: 0.55),
        edgeDark: CGColor(gray: 0, alpha: 0.16))

    static let dark = Theme(
        isDark: true,
        plain: Palette(surface: 0x16252B, ink: 0xE8F0F2, soft: 0xA4B8BE),
        selected: Palette(surface: 0xDCDBD4, ink: 0x161C1E, soft: 0x4C5353),
        pictureDim: 0.17,
        hairline: Palette.color(0xFFFFFF, alpha: 0.13),
        edgeLight: CGColor(gray: 1, alpha: 0.14),
        edgeDark: CGColor(gray: 0, alpha: 0.5))

    @MainActor static func current(for appearance: NSAppearance) -> Theme {
        var theme = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Theme.dark : .light
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            // 次要文字不再退后，图片和卷面都有清楚的边。
            theme.plain.soft = theme.plain.ink
            theme.selected.soft = theme.selected.ink
            theme.pictureDim = 0
            theme.hairline = Palette.color(theme.plain.ink, alpha: 0.7)
            theme.edgeDark = Palette.color(theme.plain.ink)
        }
        return theme
    }

    /// 卷面不透明度。留一点点透，让它像落在桌面上的东西；开了“降低透明度”就是实色。
    @MainActor static var surfaceOpacity: CGFloat { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.955 }
}

/// 来源应用的图标，全彩。
@MainActor
final class AppIcons {
    static let shared = AppIcons()
    private var cache: [String: CGImage] = [:]

    /// 第一次读某个应用的图标可能要几十毫秒，趁面板没开时一个个备好。
    func prepare(_ clips: [Clip]) {
        var seen = Set(cache.keys)
        let missing = clips.filter { seen.insert($0.appID ?? $0.appName).inserted }
        guard !missing.isEmpty else { return }
        Task {
            for clip in missing { _ = image(id: clip.appID, name: clip.appName); await Task.yield() }
        }
    }

    private var tints: [String: OKLCH] = [:]

    /// 图标给人印象最深的颜色。黑白图标（终端之类）没有彩度，卡片就是素的。
    func tint(id: String?, name: String) -> OKLCH {
        let key = id ?? name
        if let hit = tints[key] { return hit }
        guard let image = image(id: id, name: name) else { return OKLCH(0.7, 0, 0) }
        var tint = OKLCH.impression(of: image)
        if tint.chroma < 0.035 { tint.chroma = 0 }
        tints[key] = tint
        return tint
    }

    func image(id: String?, name: String) -> CGImage? {
        let key = id ?? name
        if let hit = cache[key] { return hit }
        var icon: NSImage?
        if id == "com.apple.screencaptureui" {
            icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Screenshot.app")
        } else if let id, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else if name == "其他设备" {
            icon = NSImage(systemSymbolName: "macbook.and.iphone", accessibilityDescription: nil)
        }
        guard let source = icon ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) else { return nil }
        let pixels = 72
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // 系统图标四周自带约一成留白，放大一点让它和文字齐边。
        source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels).insetBy(dx: -6, dy: -6))
        NSGraphicsContext.restoreGraphicsState()
        let result = context.makeImage()
        cache[key] = result
        return result
    }
}

/// 图标行、日期这类小字。
enum SmallText {
    static func image(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: CGColor, scale: CGFloat) -> (CGImage, CGSize)? {
        let string = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(cgColor: color) ?? .labelColor])
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let bounds = CGSize(width: ceil(width) + 2, height: ceil(size * 1.5))
        guard let context = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.textPosition = CGPoint(x: 0, y: (bounds.height - ascent - descent) / 2 + descent)
        CTLineDraw(line, context)
        return context.makeImage().map { ($0, bounds) }
    }

    @MainActor private static var widths: [String: CGFloat] = [:]

    /// 同样的“12 分钟前”会量成百上千次，记下来。
    @MainActor static func width(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular) -> CGFloat {
        let key = "\(size)/\(weight.rawValue)/\(text)"
        if let hit = widths[key] { return hit }
        if widths.count > 4_000 { widths = [:] }
        let width = measure(text, size: size, weight: weight)
        widths[key] = width
        return width
    }

    private static func measure(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)]).width)
    }
}
