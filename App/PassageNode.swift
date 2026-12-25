import AppKit
import ScrollCore

/// 卷上一段的图层。只负责画，位置每帧由 `Board` 给。
@MainActor
final class PassageNode {
    struct Look: Equatable {
        var selected: Bool
        var stage: Stage
        var current: Int
        var query: String
        var theme: Theme
        var time: String
        var scale: CGFloat
        var pieceOffset: CGFloat
    }

    let root = CALayer()
    private let body = CALayer(), picture = CALayer(), dim = CALayer(), outline = CALayer(), swatchLabel = CALayer()
    private let icon = CALayer(), time = CALayer(), details = CALayer(), aside = CALayer(), asideShade = CALayer(), asideWindow = CALayer()

    private(set) var passage: Passage
    let typeset: Typeset?
    /// 太长的文字在“一件”里单独排全文。
    var full: Typeset?
    private var look: Look?
    private var usesFull = false
    private var timeSize = CGSize.zero, detailsSize = CGSize.zero, asideSize = CGSize.zero, labelSize = CGSize.zero
    private var pictureRatio: CGFloat = 1
    private var hasPicture = false

    var clip: Clip { passage.clips[min(look?.current ?? 0, passage.clips.count - 1)] }
    var isColor: Bool { if case .color = passage.size { true } else { false } }
    var isPicture: Bool { if case .image = passage.size { true } else { false } }
    private var isTall: Bool { if case .image(let size) = passage.size { ScrollLayout.isTall(size) } else { false } }

    init(passage: Passage, typeset: Typeset?, full: Typeset?) {
        self.passage = passage
        self.typeset = typeset
        self.full = full
        for layer in [root, body, picture, dim, outline, swatchLabel, icon, time, details, aside, asideShade, asideWindow] {
            layer.anchorPoint = .zero
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "transform": NSNull(), "borderColor": NSNull()]
        }
        root.addSublayer(body)
        if typeset == nil {
            body.masksToBounds = true
            body.addSublayer(picture)
            body.addSublayer(dim)
            dim.backgroundColor = CGColor(gray: 0, alpha: 1)
            dim.opacity = 0
            root.addSublayer(outline)
            picture.minificationFilter = .trilinear
            if isColor { root.addSublayer(swatchLabel) }
        } else {
            body.minificationFilter = .trilinear
        }
        if passage.clips.count > 1 || isTall { root.addSublayer(aside) }
        if isTall {
            aside.addSublayer(asideShade)
            aside.addSublayer(asideWindow)
            aside.masksToBounds = true
        }
        icon.minificationFilter = .trilinear
        for layer in [icon, time, details] { root.addSublayer(layer) }
    }

    func update(passage: Passage) { self.passage = passage }

    // MARK: 内容

    /// 样子变了才重画位图；只是挪位置时不会走到这里面。
    func dress(_ next: Look, library: Library, words: TimeWords, contents: [String]) {
        let previous = look
        guard next != previous else { return }
        look = next
        let palette = next.selected ? next.theme.selected : next.theme.plain
        let repaint = previous == nil || previous?.selected != next.selected || previous?.theme != next.theme || previous?.scale != next.scale

        if let typeset {
            let showsFull = next.stage == .piece && full != nil
            if repaint || previous?.query != next.query || previous?.stage != next.stage || (showsFull && previous?.pieceOffset != next.pieceOffset) {
                usesFull = showsFull
                if showsFull, let full {
                    let visible = min(full.height, pieceHeight)
                    body.contents = full.image(scale: next.scale, palette: palette, query: next.query, clipHeight: visible, offset: next.pieceOffset)
                } else {
                    let factor = [typeset.dayScale, 1, typeset.pieceScale][next.stage.rawValue]
                    body.contents = typeset.image(scale: next.scale * factor, palette: palette, query: next.query)
                }
            }
        } else if isColor {
            let color = ColorValue(clip.text)
            body.backgroundColor = color.map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) }
            let ink = (color?.luminance ?? 0) > 0.35 ? CGColor(gray: 0.06, alpha: 1) : CGColor(gray: 1, alpha: 1)
            if repaint, let (image, size) = SmallText.image(clip.text, size: next.stage == .piece ? 22 : 13, color: ink, scale: next.scale) {
                swatchLabel.contents = image
                labelSize = size
            } else if previous?.stage != next.stage, let (image, size) = SmallText.image(clip.text, size: next.stage == .piece ? 22 : next.stage == .day ? 11 : 13, color: ink, scale: next.scale) {
                swatchLabel.contents = image
                labelSize = size
            }
        } else {
            let found = library.picture(for: clip, level: next.stage == .piece ? 1 : 0)
            if let found {
                picture.contents = found.image
                pictureRatio = CGFloat(found.image.height) / CGFloat(max(found.image.width, 1))
                hasPicture = true
                if isTall { aside.contents = found.image }
            }
            body.backgroundColor = hasPicture ? nil : next.theme.hairline
            dim.opacity = next.selected || next.stage == .piece ? 0 : Float(next.theme.pictureDim)
        }
        outline.borderWidth = next.selected ? 1 : 0.5
        outline.borderColor = next.selected ? Palette.color(palette.ink, alpha: 0.34) : next.theme.hairline

        if repaint || previous?.current != next.current || previous == nil { icon.contents = AppIcons.shared.image(id: clip.appID, name: clip.appName) }
        if repaint || previous?.time != next.time || previous?.current != next.current || previous?.query != next.query, let (image, size) = SmallText.image(next.time, color: Palette.color(palette.soft), scale: next.scale) {
            time.contents = image
            timeSize = size
        }
        if repaint || previous?.current != next.current || previous?.stage != next.stage {
            if next.stage == .piece, let (image, size) = SmallText.image(Self.details(of: clip, library: library), color: Palette.color(palette.soft), scale: next.scale) {
                details.contents = image
                detailsSize = size
            }
            details.isHidden = next.stage != .piece
        }
        if passage.clips.count > 1, repaint || previous?.current != next.current || previous?.query != next.query { paintContents(contents, palette: palette, scale: next.scale) }
        if isTall {
            asideShade.backgroundColor = Palette.color(palette.surface, alpha: 0.62)
            asideWindow.borderColor = Palette.color(palette.ink)
            asideWindow.borderWidth = 1
        }
    }

    /// 现在这张位图是给哪个距离画的。
    var wornStage: Stage? { look?.stage }

    func invalidate() { look = nil }

    private static func details(of clip: Clip, library: Library) -> String {
        var parts = [clip.pinnedAt == nil ? "" : "常用", clip.appName]
        switch clip.kind {
        case .image:
            if let size = clip.pixelSize { parts.append("\(Int(size.width)) × \(Int(size.height))") }
        case .text where clip.characterCount > 12: parts.append("\(clip.characterCount.formatted()) 字")
        case .file where clip.characterCount > 1: parts.append("\(clip.characterCount) 个文件")
        default: break
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "    ")
    }

    /// 一册截图的目录：当前这张是墨色，其余退后。
    private func paintContents(_ titles: [String], palette: Palette, scale: CGFloat) {
        let current = look?.current ?? 0, visible = 9, leading: CGFloat = 21
        let first = max(0, min(current - visible / 2, titles.count - visible)), shown = Array(titles.enumerated())[first..<min(first + visible, titles.count)]
        let width = max(24, shown.map { SmallText.width($0.element, size: 13) }.max() ?? 0) + 4
        let size = CGSize(width: width, height: CGFloat(shown.count) * leading)
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        for (row, entry) in shown.enumerated() {
            let color = Palette.color(entry.offset == current ? palette.ink : palette.soft)
            guard let (image, bounds) = SmallText.image(entry.element, size: 13, weight: entry.offset == current ? .semibold : .regular, color: color, scale: scale) else { continue }
            context.draw(image, in: CGRect(x: 0, y: size.height - CGFloat(row + 1) * leading, width: bounds.width, height: bounds.height))
        }
        aside.contents = context.makeImage()
        asideSize = size
    }

    var pieceHeight: CGFloat = 560
    /// 全文或长图还能往下滚多少。
    var pieceOverflow: CGFloat {
        if let full { return max(0, full.height - pieceHeight) }
        // 太宽的长图显示时缩到 900 点宽，能滚多远要按缩过的高度算。
        if isTall, case .image(let size) = passage.size { return max(0, size.height * min(1, 900 / size.width) - (pieceHeight + 20)) }
        return 0
    }

    // MARK: 位置

    func place(_ p: Placement, stage z: CGFloat, pieceOffset: CGFloat) {
        let top = p.ground - p.height
        if let typeset {
            let bleed = Typeset.bleed
            if usesFull, let full {
                let k = p.width / full.width
                body.frame = CGRect(x: p.x - bleed.left * k, y: top - bleed.top * k, width: (full.width + bleed.left + bleed.right) * k, height: (min(full.height, pieceHeight) + bleed.top + bleed.bottom) * k)
            } else {
                let k = p.scale
                body.frame = CGRect(x: p.x - bleed.left * k, y: p.ground - (typeset.height + bleed.top) * k, width: (typeset.width + bleed.left + bleed.right) * k, height: (typeset.height + bleed.top + bleed.bottom) * k)
            }
        } else {
            body.frame = CGRect(x: p.x, y: top, width: p.width, height: p.height)
            outline.frame = body.frame
            dim.frame = body.bounds
            if isTall {
                let whole = p.width * pictureRatio, offset = z > 1 ? pieceOffset * (z - 1) : 0
                picture.frame = CGRect(x: 0, y: -offset, width: p.width, height: whole)
                let miniWidth = min(46, p.height / pictureRatio), shown = min(1, p.height / max(whole, 1)), start = offset / max(whole, 1)
                aside.frame = CGRect(x: p.x + p.width + 12, y: top, width: miniWidth, height: miniWidth * pictureRatio)
                let mini = aside.bounds
                asideShade.frame = CGRect(x: 0, y: mini.height * (start + shown), width: mini.width, height: mini.height * max(0, 1 - start - shown))
                asideWindow.frame = CGRect(x: 0, y: mini.height * start, width: mini.width, height: mini.height * shown)
            } else {
                picture.frame = body.bounds
            }
            if isColor {
                swatchLabel.frame = CGRect(x: p.x + min(12, p.width * 0.1), y: p.ground - labelSize.height - (z > 1.5 ? 16 : 8), width: labelSize.width, height: labelSize.height)
            }
        }
        if passage.clips.count > 1 {
            let k = min(p.scale, 1.15)
            aside.frame = CGRect(x: p.x + p.width + 16 * p.scale, y: p.ground - asideSize.height * k + 4, width: asideSize.width * k, height: asideSize.height * k)
        }
        let small: CGFloat = z < 1 ? 0.9 + 0.1 * max(0, z) : 1, y = p.ground + p.captionGap
        icon.frame = CGRect(x: p.x - 0.5, y: y, width: 18 * small, height: 18 * small)
        time.frame = CGRect(x: p.x + 25 * small, y: y + (18 * small - timeSize.height * small) / 2, width: timeSize.width * small, height: timeSize.height * small)
        details.frame = CGRect(x: time.frame.maxX + 14, y: time.frame.minY, width: detailsSize.width, height: detailsSize.height)
    }

    static func captionWidth(_ text: String) -> CGFloat { 25 + SmallText.width(text) + 2 }
}
