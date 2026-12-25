import AppKit
import CoreText

/// 界面只有两种角色：卷面和墨。
public struct Palette: Hashable, Sendable {
    public var surface: UInt32, ink: UInt32, soft: UInt32

    public init(surface: UInt32, ink: UInt32, soft: UInt32) {
        self.surface = surface
        self.ink = ink
        self.soft = soft
    }

    public static func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

/// 排好的一段字。坐标原点在左上；`height` 的下沿就是地平线。
public struct Typeset: @unchecked Sendable {
    public struct Line {
        var line: CTLine
        var text: String
        var x: CGFloat = 0
        var baseline: CGFloat
    }

    public var lines: [Line]
    public var width: CGFloat
    /// 从第一行字顶到地平线。
    public var height: CGFloat
    /// 缩到“一天”、放到“一件”时相对“一行”的比例。
    public var dayScale: CGFloat
    public var pieceScale: CGFloat
    public var isTruncated = false
    /// 文件条目上方的线稿纸页占去的高度。
    var pageIcon: PageIcon?

    /// 单独一行字，给空状态和提示用。
    public init(line string: NSAttributedString, size: CGFloat) {
        let line = CTLineCreateWithAttributedString(string)
        lines = [Line(line: line, text: string.string, baseline: size * 0.86)]
        width = CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up)
        height = size * 0.96
        dayScale = 1
        pieceScale = 1
    }

    init(lines: [Line], width: CGFloat, height: CGFloat, dayScale: CGFloat, pieceScale: CGFloat) {
        self.lines = lines
        self.width = width
        self.height = height
        self.dayScale = dayScale
        self.pieceScale = pieceScale
    }

    struct PageIcon {
        var isFolder: Bool
        var size = CGSize(width: 26, height: 33)
    }

    /// 位图四周留出的余量，给出头的笔画和下伸的字母。
    public static let bleed = NSEdgeInsets(top: 10, left: 8, bottom: 18, right: 8)

    /// 画成位图。文字在后台画好再交给图层，滚动时不再排版。
    public func image(scale: CGFloat, palette: Palette, query: String = "", clipHeight: CGFloat? = nil, offset: CGFloat = 0) -> CGImage? {
        let bleed = Self.bleed
        let visible = clipHeight ?? height
        let size = CGSize(width: width + bleed.left + bleed.right, height: visible + bleed.top + bleed.bottom)
        let pixelWidth = Int((size.width * scale).rounded(.up)), pixelHeight = Int((size.height * scale).rounded(.up))
        guard pixelWidth > 0, pixelHeight > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: bleed.left, y: size.height - bleed.top + offset)
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)

        if let pageIcon { draw(pageIcon, in: context, color: Palette.color(palette.ink)) }
        let marks = Self.hits(of: query, in: lines.map(\.text))
        for (index, line) in lines.enumerated() where line.baseline > offset - 60 && line.baseline < offset + visible + 80 {
            draw(line, in: context, ink: Palette.color(palette.ink), soft: Palette.color(palette.soft))
            for range in marks[index] ?? [] { invert(range, of: line, in: context, palette: palette) }
        }
        return context.makeImage()
    }

    private func draw(_ line: Line, in context: CGContext, ink: CGColor, soft: CGColor) {
        for run in CTLineGetGlyphRuns(line.line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            context.setFillColor(attributes[Typesetter.softKey] != nil ? soft : ink)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: line.x, y: -line.baseline)
            CTRunDraw(run, context, CFRange())
        }
    }

    /// 命中的字和选中的条目用同一种写法：反白。
    private func invert(_ range: Range<Int>, of line: Line, in context: CGContext, palette: Palette) {
        let start = CTLineGetOffsetForStringIndex(line.line, range.lowerBound, nil), end = CTLineGetOffsetForStringIndex(line.line, range.upperBound, nil)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        CTLineGetTypographicBounds(line.line, &ascent, &descent, nil)
        let box = CGRect(x: line.x + start - 1, y: -line.baseline - descent * 0.72, width: end - start + 2, height: ascent + descent * 0.72)
        context.saveGState()
        context.clip(to: box)
        context.setFillColor(Palette.color(palette.ink))
        context.fill(box)
        draw(line, in: context, ink: Palette.color(palette.surface), soft: Palette.color(palette.surface))
        context.restoreGState()
    }

    private func draw(_ icon: PageIcon, in context: CGContext, color: CGColor) {
        let w = icon.size.width, h = icon.size.height, path = CGMutablePath()
        if icon.isFolder {
            path.addLines(between: [CGPoint(x: 0.6, y: -6), CGPoint(x: 11, y: -6), CGPoint(x: 14.500, y: -10), CGPoint(x: w + 5, y: -10), CGPoint(x: w + 5, y: -h + 1), CGPoint(x: 0.6, y: -h + 1)])
            path.closeSubpath()
        } else {
            let fold: CGFloat = 8
            path.addLines(between: [CGPoint(x: 0.6, y: -0.6), CGPoint(x: w - fold, y: -0.6), CGPoint(x: w - 0.6, y: -fold), CGPoint(x: w - 0.6, y: -h + 0.6), CGPoint(x: 0.6, y: -h + 0.6)])
            path.closeSubpath()
            path.addLines(between: [CGPoint(x: w - fold, y: -0.6), CGPoint(x: w - fold, y: -fold), CGPoint(x: w - 0.6, y: -fold)])
        }
        context.addPath(path)
        context.setStrokeColor(color)
        context.setLineWidth(1.2)
        context.setLineJoin(.round)
        context.strokePath()
    }

    /// 命中可能跨行，所以先把各行连起来找，再拆回每一行。下标是 UTF-16。
    static func hits(of query: String, in lines: [String]) -> [Int: [Range<Int>]] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map { Array($0.utf16) }
        guard !terms.isEmpty else { return [:] }
        var units: [UInt16] = [], places: [(line: Int, offset: Int)] = []
        for (index, line) in lines.enumerated() {
            for (offset, unit) in line.lowercased().utf16.enumerated() where unit != 32 && unit != 10 {
                units.append(unit)
                places.append((index, offset))
            }
        }
        var result: [Int: [Range<Int>]] = [:]
        for term in terms where term.count <= units.count {
            var start = 0
            while start + term.count <= units.count {
                guard units[start..<start + term.count].elementsEqual(term) else { start += 1; continue }
                let hit = places[start..<start + term.count]
                for line in Set(hit.map(\.line)) {
                    let offsets = hit.filter { $0.line == line }.map(\.offset)
                    if let low = offsets.min(), let high = offsets.max() { result[line, default: []].append(low..<high + 1) }
                }
                start += term.count
            }
        }
        return result
    }
}
