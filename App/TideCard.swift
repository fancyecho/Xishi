import AppKit
import ScrollCore

/// Tide 的颜色。底子冷而干净，暖色只给被选中的那一件。
struct TideTheme: Equatable {
    var isDark: Bool

    var ink: UInt32 { isDark ? 0xEEF3F6 : 0x14202A }
    var soft: UInt32 { isDark ? 0xB4C1CB : 0x465560 }
    var shade: CGFloat { isDark ? 0.12 : 0.055 }
    var glow: Float { isDark ? 0.40 : 0.30 }

    /// 纸和边框的颜色跟着来源应用走，但明度统一、彩度很低，怎么混在一起都不花。
    func paper(_ tint: OKLCH) -> OKLCH { OKLCH(isDark ? 0.335 : 0.985, min(tint.chroma, isDark ? 0.007 : 0.008), tint.hue) }
    func mat(_ tint: OKLCH) -> OKLCH { OKLCH(isDark ? 0.56 : 0.86, min(tint.chroma * 0.5, isDark ? 0.034 : 0.052), tint.hue) }
    func light(_ tint: OKLCH) -> OKLCH { OKLCH(isDark ? 0.66 : 0.76, min(tint.chroma * 1.1, 0.13), tint.hue) }

    @MainActor static func current(for appearance: NSAppearance) -> TideTheme { TideTheme(isDark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) }
}

/// 一张卡片的图层。尺寸和位置每帧由 `TideSurface` 给，这里只管把内容摆进去。
@MainActor
final class TideCard {
    static let height: CGFloat = 188, half: CGFloat = 89, split: CGFloat = 10, corner: CGFloat = 14, mat: CGFloat = 2.5

    struct Look: Equatable {
        var inner = 0, query = "", isDark = false, isSharp = false, level = 0, scale: CGFloat = 2
    }

    let root = CALayer()
    private let shadow = CALayer(), face = CALayer(), content = CALayer(), full = CALayer(), shade = CALayer(), gloss = CAGradientLayer(), glossShape = CAShapeLayer(), sheen = CAGradientLayer()
    /// 来源图标像印章一样压在卡片下沿；浮起时从图标里展开成一枚小签。
    private let seal = CALayer(), sealIcon = CALayer(), sealText = CALayer()
    private let badge = CALayer()
    private var sealKey = "", sealTextSize = CGSize.zero
    private let backs = [CALayer(), CALayer()]
    let clips: [Clip]
    let typeset: Typeset?
    var fullText: Typeset?
    /// 两张叠一列时各占一半高。
    let isHalf: Bool
    var tall: CGFloat { isHalf ? Self.half : Self.height }
    /// 自己想要的宽度；叠成一列的两张用同一个 `width`，取宽的那个。
    let natural: CGFloat
    var width: CGFloat
    private let textScale: CGFloat
    private var look: Look?
    private var ratio: CGFloat = 1, pointSize = CGSize(width: 1, height: 1)
    private(set) var tint = OKLCH(0.7, 0, 0)
    private var fullRendered: (offset: CGFloat, dark: Bool, query: String)?

    /// 从旧位置滑到新位置，增删和搜索时卡片不会瞬移。
    var drift = Spring(0), hop = Spring(0), rise = Spring(1), lastX: CGFloat?, lastBottom: CGFloat?
    var frame = CGRect.zero

    let isPicture: Bool
    private var isColor: Bool { clips[0].kind == .color }

    /// `strip` 是半张卡片里的排法；颜色没有文字排版，只传 `isHalf`。
    init(clips: [Clip], library: Library, isHalf: Bool = false, strip: Typeset? = nil) {
        self.clips = clips
        self.isHalf = isHalf
        let clip = clips[0]
        isPicture = clip.hasPicture
        typeset = isPicture ? nil : isHalf ? strip : Typesetter.card(clip)
        fileIcon = clip.kind == .file && !isPicture ? Self.icon(for: clip) : nil
        if isHalf {
            // 右边留出图标的位置。
            textScale = 1
            natural = typeset.map { max(($0.width + 66).rounded(), 128) } ?? 128
        } else if let typeset {
            // 放得下就放，放不下就缩；宽度夹在一个好看的范围里。
            let room = Self.height - 16 - 24 - (fileIcon == nil ? 0 : Self.iconSide + 12), k = min(0.86, room / typeset.height, 300 / typeset.width)
            let isBody = typeset.dayScale == 1
            textScale = isBody || clip.kind == .code || clip.kind == .json ? min(1, room / typeset.height, 312 / typeset.width) : k
            natural = min(max((typeset.width * textScale + 36).rounded(), 128), 348)
        } else if isPicture {
            let size = library.pointSize(of: clip)
            textScale = 1
            natural = Self.pictureWidth(size)
        } else {
            textScale = 1
            natural = 128
        }
        width = natural
        for layer in [root, shadow, face, content, full, shade, gloss, seal, sealIcon, sealText, badge] + backs { layer.actions = Self.quiet }
        glossShape.actions = Self.quiet
        root.anchorPoint = CGPoint(x: 0.5, y: 1)
        if clips.count > 1 { backs.forEach { root.addSublayer($0) } }
        root.addSublayer(shadow)
        root.addSublayer(face)
        for layer in [content, iconLayer, full, sheen, shade] { face.addSublayer(layer) }
        iconLayer.actions = Self.quiet
        iconLayer.contents = fileIcon
        iconLayer.minificationFilter = .trilinear
        root.addSublayer(gloss)
        // 半张的图标待在卡片里面不动，否则会压到下面那张；小签只有字。
        if isHalf { root.addSublayer(sealIcon) }
        root.addSublayer(seal)
        seal.addSublayer(sealText)
        if !isHalf { seal.addSublayer(sealIcon) }
        sealText.masksToBounds = true
        sealText.contentsGravity = .left
        sealIcon.minificationFilter = .trilinear
        seal.shadowColor = Palette.color(0x040E1A)
        seal.shadowOffset = CGSize(width: 0, height: 2)
        seal.shadowRadius = 5
        sheen.actions = Self.quiet
        sheen.type = .radial
        sheen.startPoint = CGPoint(x: 0.5, y: 0.5)
        sheen.endPoint = CGPoint(x: 1, y: 1)
        sheen.colors = [CGColor(gray: 1, alpha: 0.26), CGColor(gray: 1, alpha: 0.08), CGColor(gray: 1, alpha: 0)]
        sheen.locations = [0, 0.45, 1]
        sheen.opacity = 0
        face.masksToBounds = true
        for layer in [face, shadow] + backs { layer.cornerCurve = .continuous }
        shade.backgroundColor = Palette.color(0x07121E)
        content.minificationFilter = .trilinear
        full.opacity = 0
        shadow.shadowColor = Palette.color(0x040E1A)
        // 顶边一线高光，往下就没了，像光从上面擦过去。
        gloss.colors = [CGColor(gray: 1, alpha: 0.62), CGColor(gray: 1, alpha: 0.16), CGColor(gray: 1, alpha: 0.05)]
        gloss.locations = [0, 0.35, 1]
        glossShape.fillColor = nil
        glossShape.strokeColor = CGColor(gray: 0, alpha: 1)
        glossShape.lineWidth = 1
        gloss.mask = glossShape
    }

    static let iconSide: CGFloat = 52
    private let iconLayer = CALayer()
    private let fileIcon: CGImage?

    /// 小块截图按原大小放在纸上，其余占满卡片。
    static func pictureWidth(_ size: CGSize) -> CGFloat {
        size.height < 110 ? min(max(size.width + 40, 160), 348) : min(max((height * size.width / max(size.height, 1)).rounded(), 112), 348)
    }

    /// 访达里看到的那个图标。
    private static func icon(for clip: Clip) -> CGImage? {
        guard let folder = clip.title, let name = clip.text.split(separator: "\n").first else { return nil }
        var box = CGRect(x: 0, y: 0, width: 128, height: 128)
        return NSWorkspace.shared.icon(forFile: URL(filePath: folder).appending(path: String(name)).path).cgImage(forProposedRect: &box, context: nil, hints: nil)
    }

    static let quiet: [String: any CAAction] = Dictionary(uniqueKeysWithValues: ["contents", "bounds", "position", "opacity", "hidden", "backgroundColor", "transform", "borderColor", "borderWidth", "cornerRadius", "shadowPath", "shadowOpacity", "path", "zPosition", "sublayers", "onOrderIn", "onOrderOut"].map { ($0, NSNull()) })

    // MARK: 内容

    func dress(_ next: Look, theme: TideTheme, library: Library) {
        guard next != look else { return }
        let old = look, clip = clips[min(next.inner, clips.count - 1)]
        look = next
        if old == nil || old?.isDark != next.isDark || old?.inner != next.inner { tint = AppIcons.shared.tint(id: clip.appID, name: clip.appName) }
        let paper = theme.paper(tint)
        if let typeset {
            face.backgroundColor = paper.color()
            face.borderColor = theme.mat(tint).color()
            let sharpness = next.scale * textScale * (next.isSharp ? TideSurface.heroScale : 1) * (next.level > 0 ? 1.5 : 1)
            content.contents = typeset.image(scale: sharpness, palette: palette(theme), query: next.query)
        } else if isColor {
            let value = ColorValue(clip.text)
            face.backgroundColor = value.map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
            tint = value.map { OKLCH(red: $0.red, green: $0.green, blue: $0.blue) } ?? tint
            let ink = (value?.luminance ?? 0) > 0.35 ? CGColor(gray: 0.06, alpha: 1) : CGColor(gray: 1, alpha: 1)
            if let (image, size) = Self.swatchText(clip.text, value: value, color: ink, scale: next.scale * 1.3) { content.contents = image; pointSize = size }
        } else if let found = library.picture(for: clip, level: next.level) {
            content.contents = found.image
            ratio = CGFloat(found.image.height) / CGFloat(max(found.image.width, 1))
            pointSize = found.pointSize
            if old?.inner != next.inner || impression == nil { impression = OKLCH.impression(of: found.image) }
            face.backgroundColor = paper.color()
        } else {
            face.backgroundColor = theme.mat(tint).color()
        }
        sealIcon.contents = AppIcons.shared.image(id: clip.appID, name: clip.appName)
        seal.backgroundColor = OKLCH(theme.isDark ? 0.40 : 1, theme.isDark ? 0.005 : 0, tint.hue).color()
        for back in backs { back.backgroundColor = theme.mat(tint).color() }
        fullRendered = nil
    }

    /// 小签上的字：来源、时间、大小。
    func label(_ details: String, theme: TideTheme, scale: CGFloat) {
        let clip = clips[min(look?.inner ?? 0, clips.count - 1)], name = clip.appName.isEmpty ? "未知来源" : clip.appName, key = "\(name)/\(details)/\(theme.isDark)"
        guard key != sealKey else { return }
        sealKey = key
        guard let (left, a) = SmallText.image(name, size: 12.5, weight: .semibold, color: Palette.color(theme.ink), scale: scale * 1.2), let (right, b) = SmallText.image(details, size: 12, color: Palette.color(theme.soft), scale: scale * 1.2) else { return }
        let size = CGSize(width: a.width + 9 + b.width, height: 20), pixels = scale * 1.2
        guard let context = CGContext(data: nil, width: Int(size.width * pixels), height: Int(size.height * pixels), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: pixels, y: pixels)
        context.draw(left, in: CGRect(x: 0, y: (size.height - a.height) / 2, width: a.width, height: a.height))
        context.draw(right, in: CGRect(x: a.width + 9, y: (size.height - b.height) / 2, width: b.width, height: b.height))
        sealText.contents = context.makeImage()
        sealText.contentsScale = pixels
        sealTextSize = size
    }

    private func placeSeal(size: CGSize, lift: CGFloat, zoom: CGFloat) {
        if isHalf { placeHalfSeal(size: size, lift: lift, zoom: zoom); return }
        let open = max(0, min(1, (lift - 0.3) / 0.7)), icon: CGFloat = 22, height = icon + 8 * open
        let width = sealTextSize.width > 0 ? icon + (sealTextSize.width + 22) * open + 4 * open : icon
        // 压在下沿上，一半在里一半在外。
        seal.frame = CGRect(x: (size.width - width) / 2, y: size.height - height / 2 + 3, width: width, height: height)
        seal.cornerRadius = height / 2
        seal.shadowOpacity = Float(0.24 * open)
        seal.shadowPath = CGPath(roundedRect: seal.bounds, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
        // 收起时只剩图标自己，底色一起退掉。
        seal.backgroundColor = seal.backgroundColor?.copy(alpha: open)
        let inset = 5 * open, side = height - 2 * inset
        sealIcon.frame = CGRect(x: inset, y: inset, width: side, height: side)
        sealText.frame = CGRect(x: inset + side + 7, y: (height - sealTextSize.height) / 2, width: max(0, width - inset - side - 7 - 8), height: sealTextSize.height)
        sealText.opacity = Float(max(0, open * 1.6 - 0.6))
    }

    private func placeHalfSeal(size: CGSize, lift: CGFloat, zoom: CGFloat) {
        let k = min(size.height / tall, 1.4), side = 20 * k, open = max(0, min(1, (lift - 0.3) / 0.7)), height: CGFloat = 26
        sealIcon.frame = CGRect(x: size.width - 14 * k - side, y: (size.height - side) / 2, width: side, height: side)
        sealIcon.opacity = Float(1 - min(1, zoom * 2))
        let width = (sealTextSize.width + 22) * (0.86 + 0.14 * open)
        seal.frame = CGRect(x: (size.width - width) / 2, y: size.height - height / 2 + 3, width: width, height: height)
        seal.cornerRadius = height / 2
        seal.opacity = Float(open)
        seal.shadowOpacity = Float(0.24 * open)
        seal.shadowPath = CGPath(roundedRect: seal.bounds, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
        sealText.frame = CGRect(x: 11, y: (height - sealTextSize.height) / 2, width: max(0, width - 20), height: sealTextSize.height)
        sealText.opacity = 1
    }

    /// 指针在浮起的卡片上时，有一小片光跟着它。
    func shine(at point: CGPoint?, strength: CGFloat) {
        guard let point, isPicture || isColor else { sheen.opacity = 0; return }
        let reach = max(frame.width, frame.height) * 0.75
        sheen.frame = CGRect(x: point.x - reach, y: point.y - reach, width: reach * 2, height: reach * 2)
        sheen.opacity = Float(strength)
    }

    private static func swatchText(_ text: String, value: ColorValue?, color: CGColor, scale: CGFloat) -> (CGImage, CGSize)? {
        guard let (top, a) = SmallText.image(text, size: 14, weight: .semibold, color: color, scale: scale) else { return nil }
        guard let value, let faded = color.copy(alpha: 0.72), let (below, b) = SmallText.image("\(Int((value.red * 255).rounded()))  \(Int((value.green * 255).rounded()))  \(Int((value.blue * 255).rounded()))", size: 11.5, color: faded, scale: scale) else { return (top, a) }
        let size = CGSize(width: max(a.width, b.width), height: a.height + b.height - 2)
        let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.scaleBy(x: scale, y: scale)
        context?.draw(top, in: CGRect(x: 0, y: size.height - a.height, width: a.width, height: a.height))
        context?.draw(below, in: CGRect(x: 0, y: 0, width: b.width, height: b.height))
        return context?.makeImage().map { ($0, size) }
    }

    /// 按住 ⌘ 时左上角的数字。
    func number(_ digit: Int?, theme: TideTheme, scale: CGFloat) {
        guard let digit else { badge.isHidden = true; return }
        if badge.superlayer == nil { root.addSublayer(badge) }
        badge.isHidden = false
        badge.frame = CGRect(x: isHalf ? 6 : 9, y: isHalf ? 6 : 9, width: 24, height: 24)
        badge.cornerRadius = 12
        badge.backgroundColor = Palette.color(theme.isDark ? 0xEEF3F6 : 0x14202A, alpha: 0.92)
        guard badge.name != "\(digit)\(theme.isDark)" else { return }
        badge.name = "\(digit)\(theme.isDark)"
        badge.sublayers?.forEach { $0.removeFromSuperlayer() }
        if let (image, size) = SmallText.image("\(digit)", size: 13, weight: .bold, color: Palette.color(theme.isDark ? 0x14202A : 0xFFFFFF), scale: scale) {
            let mark = CALayer()
            mark.contents = image
            mark.frame = CGRect(x: 12 - (size.width - 2) / 2, y: 12 - size.height / 2, width: size.width, height: size.height)
            badge.addSublayer(mark)
        }
    }

    private var impression: OKLCH?
    /// 照在玻璃上的光：图片用自己的颜色，文字用来源应用的颜色。
    func light(_ theme: TideTheme) -> CGColor { theme.light(isPicture ? impression ?? tint : tint).color() }

    private func palette(_ theme: TideTheme) -> Palette { Palette(surface: theme.paper(tint).hex, ink: theme.ink, soft: theme.soft) }

    var worn: Look? { look }
    func invalidate() { look = nil }

    // MARK: “一件”

    private static let pieceInset: CGFloat = 46

    /// 放大后多大。图片不超过原始大小，文字给足留白。
    func pieceSize(limit: CGSize) -> CGSize {
        if isPicture {
            let natural = pointSize.width > 1 ? pointSize : CGSize(width: width, height: Self.height)
            if ScrollLayout.isTall(natural) { return CGSize(width: min(natural.width, 860), height: limit.height) }
            let k = min(1, limit.width / natural.width, limit.height / natural.height)
            // 小截图至少和选中时一样大，四周留空，不硬放大。
            return CGSize(width: max(natural.width * k, width * TideSurface.heroScale), height: max(natural.height * k, Self.height * TideSurface.heroScale))
        }
        if let fullText { return CGSize(width: fullText.width + 2 * Self.pieceInset, height: min(fullText.height + 2 * Self.pieceInset, limit.height)) }
        if let typeset {
            let k = pieceTextScale(typeset, limit: limit)
            return CGSize(width: max(typeset.width * k + 2 * Self.pieceInset, 440), height: max(typeset.height * k + 2 * Self.pieceInset, 250))
        }
        return CGSize(width: 440, height: 440)
    }

    private func pieceTextScale(_ typeset: Typeset, limit: CGSize) -> CGFloat {
        min(typeset.pieceScale, (min(limit.width, 1_000) - 2 * Self.pieceInset) / typeset.width, (limit.height - 2 * Self.pieceInset) / typeset.height)
    }

    /// 还能往下滚多少。
    func overflow(limit: CGSize) -> CGFloat {
        let size = pieceSize(limit: limit)
        if isPicture { return max(0, size.width * ratio - size.height) }
        return fullText.map { max(0, $0.height - (size.height - 2 * Self.pieceInset)) } ?? 0
    }

    /// 长段和代码从上往下读；命令、链接、文件名这类“一眼认出”的靠下放。
    private var readsFromTop: Bool {
        switch clips[0].kind {
        case .code, .json: true
        case .text: switch Voice.of(clips[0].text) {
            case .hanProse, .englishProse: true
            case .englishLine: clips[0].text.count > 44
            default: false
            }
        default: false
        }
    }

    // MARK: 摆放

    /// `size` 是这一刻的实际大小；`lift` 0 静止、1 在浪峰；`zoom` 0 到 1 是放大到“一件”的进度。
    func place(center x: CGFloat, bottom y: CGFloat, size: CGSize, lift: CGFloat, zoom: CGFloat, shade dark: CGFloat, limit: CGSize, offset: CGFloat, theme: TideTheme) {
        let k = size.height / tall, corner = min(Self.corner * k, 22), bounds = CGRect(origin: .zero, size: size)
        frame = CGRect(x: x - size.width / 2, y: y - size.height, width: size.width, height: size.height)
        root.bounds = bounds
        root.position = CGPoint(x: x, y: y)
        face.frame = bounds
        face.cornerRadius = corner
        let edge = typeset == nil ? 0 : Self.mat * min(k, 1.6)
        face.borderWidth = edge
        placeSeal(size: size, lift: max(lift, zoom), zoom: zoom)
        shade.frame = bounds
        shade.opacity = Float(dark)
        shadow.frame = bounds
        shadow.shadowPath = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: corner, cornerHeight: corner, transform: nil)
        shadow.shadowOpacity = Float(0.20 + 0.12 * lift)
        shadow.shadowRadius = 6 + 9 * lift
        shadow.shadowOffset = CGSize(width: 0, height: 4 + 6 * lift)
        gloss.frame = bounds
        glossShape.frame = bounds
        glossShape.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: corner - 0.5, cornerHeight: corner - 0.5, transform: nil)
        for (n, back) in backs.enumerated() where clips.count > 1 {
            let step = CGFloat(n + 1) * 5 * k
            back.frame = bounds.insetBy(dx: step * 1.5, dy: 0).offsetBy(dx: 0, dy: -step)
            back.cornerRadius = corner
            back.opacity = Float((n == 0 ? 0.9 : 0.55) * (1 - zoom))
            back.zPosition = CGFloat(-1 - n)
        }

        if let typeset {
            let bleed = Typeset.bleed, inset = 18 * k
            let group = typeset.height * textScale * k + (fileIcon == nil ? 0 : (Self.iconSide + 10) * k)
            // 短的居中；长的从上往下读，靠上放。
            var scale = textScale * k, left = inset, bottom = readsFromTop ? 17 * k + typeset.height * textScale * k : (size.height + group) / 2 - (isHalf ? 0 : 3 * k)
            if zoom > 0, fullText == nil {
                let big = pieceTextScale(typeset, limit: limit)
                scale = mix(scale, big, zoom)
                left = mix(inset, (size.width - typeset.width * big) / 2, zoom)
                bottom = mix(bottom, (size.height + typeset.height * big) / 2, zoom)
            }
            content.frame = CGRect(x: left - bleed.left * scale, y: bottom - (typeset.height + bleed.top) * scale, width: (typeset.width + bleed.left + bleed.right) * scale, height: (typeset.height + bleed.top + bleed.bottom) * scale)
            if fileIcon != nil {
                let side = Self.iconSide * k
                iconLayer.frame = CGRect(x: left - 3 * k, y: content.frame.minY + bleed.top * scale - side - 10 * k, width: side, height: side)
            }
            if let fullText {
                content.opacity = Float(max(0, 1 - zoom * 2))
                full.opacity = Float(max(0, zoom * 2 - 1))
                if zoom > 0.4 { placeFull(fullText, size: size, limit: limit, offset: offset, theme: theme) }
            }
        } else if isColor {
            let s = min(k, 1.6)
            content.frame = CGRect(x: 15 * s, y: isHalf ? (size.height - pointSize.height * s) / 2 : size.height - (pointSize.height + 20) * s, width: pointSize.width * s, height: pointSize.height * s)
        } else {
            let natural = CGSize(width: pointSize.width, height: pointSize.width * ratio)
            if natural.height < 110, natural.height > 1 {
                // 小块截图：按原大小居中，四周是纸。
                let s = min(1 + (k - 1) * 0.6, (size.width - 24) / natural.width)
                content.frame = CGRect(x: (size.width - natural.width * s) / 2, y: (size.height - natural.height * s) / 2, width: natural.width * s, height: natural.height * s)
            } else {
                var w = size.width, h = w * ratio
                if h < size.height { (w, h) = (size.height / max(ratio, 0.01), size.height) }
                content.frame = CGRect(x: (size.width - w) / 2, y: -offset * zoom, width: w, height: h)
            }
        }
    }

    private func placeFull(_ typeset: Typeset, size: CGSize, limit: CGSize, offset: CGFloat, theme: TideTheme) {
        let final = pieceSize(limit: limit), visible = final.height - 2 * Self.pieceInset, query = look?.query ?? ""
        if fullRendered == nil || fullRendered! != (offset, theme.isDark, query) {
            full.contents = typeset.image(scale: look?.scale ?? 2, palette: palette(theme), query: query, clipHeight: min(typeset.height, visible), offset: offset)
            fullRendered = (offset, theme.isDark, query)
        }
        let k = size.width / final.width, bleed = Typeset.bleed
        full.frame = CGRect(x: (Self.pieceInset - bleed.left) * k, y: (Self.pieceInset - bleed.top) * k, width: (typeset.width + bleed.left + bleed.right) * k, height: (min(typeset.height, visible) + bleed.top + bleed.bottom) * k)
    }

    private var fade: CAGradientLayer?

    /// 伸到玻璃外面的那一截淡掉。`left`、`right` 是玻璃边缘在卡片里的位置，不越界就是空。
    func cut(left: CGFloat?, right: CGFloat?) {
        guard left != nil || right != nil else { if root.mask != nil { root.mask = nil }; return }
        let mask = fade ?? {
            let mask = CAGradientLayer()
            mask.actions = Self.quiet.merging(["colors": NSNull(), "locations": NSNull()]) { $1 }
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            fade = mask
            return mask
        }()
        let pad: CGFloat = 40, reach: CGFloat = 54, width = root.bounds.width + 2 * pad
        mask.frame = root.bounds.insetBy(dx: -pad, dy: -pad)
        let clear = CGColor(gray: 0, alpha: 0), solid = CGColor(gray: 0, alpha: 1)
        if let left {
            mask.colors = [clear, solid]
            mask.locations = [NSNumber(value: Double((left + pad) / width)), NSNumber(value: Double((left + pad + reach) / width))]
        } else if let right {
            mask.colors = [solid, clear]
            mask.locations = [NSNumber(value: Double((right + pad - reach) / width)), NSNumber(value: Double((right + pad) / width))]
        }
        root.mask = mask
    }

    func snapshot(theme: TideTheme) -> NSImage? {
        guard let contents = content.contents else { return nil }
        return NSImage(cgImage: contents as! CGImage, size: .zero)
    }
}
