import CoreGraphics
import Foundation

/// 远近轴上的三个距离。
public enum Stage: Int, CaseIterable, Sendable {
    case day, row, piece
}

/// 卷上的一段。连续的相似截图合成一册，只占一段。
public struct Passage: Sendable, Identifiable {
    public var clips: [Clip]
    public var size: PassageSize
    /// 图标加时间那一行的宽度，避免相邻两段的时间撞在一起。
    public var captionWidth: CGFloat
    /// 右侧目录（一册截图）或总览（极长图）占的宽度。
    public var asideWidth: CGFloat
    /// 这一段之前隔了夜，写在空白里的日期。
    public var dayLabel: String?

    public var id: Int64 { clips[0].id }

    public init(clips: [Clip], size: PassageSize, captionWidth: CGFloat = 80, asideWidth: CGFloat = 0, dayLabel: String? = nil) {
        self.clips = clips
        self.size = size
        self.captionWidth = captionWidth
        self.asideWidth = asideWidth
        self.dayLabel = dayLabel
    }
}

public enum PassageSize: Sendable {
    /// 文字：整块按比例缩放。`piece` 有值时，“一件”用它单独排的全文尺寸。
    case text(CGSize, day: CGFloat, pieceScale: CGFloat, piece: CGSize?)
    /// 图片：原始点尺寸。
    case image(CGSize)
    case color
}

/// 某一段在某个距离下的位置。所有坐标都在卷面内，原点在左上。
public struct Placement: Hashable, Sendable {
    public var x: CGFloat = 0
    /// 地平线。
    public var ground: CGFloat = 0
    /// 这一段的上下边，选中条就画这么高。
    public var top: CGFloat = 0, bottom: CGFloat = 0
    public var width: CGFloat = 0, height: CGFloat = 0
    /// 含右侧目录在内的总宽。
    public var span: CGFloat = 0
    /// 选中条在内容左右各多出多少。
    public var leading: CGFloat = 0, trailing: CGFloat = 0
    /// 图标行离地平线多远。
    public var captionGap: CGFloat = 0
    /// 相对“一行”的缩放比例，只对文字、图标行和目录有意义。
    public var scale: CGFloat = 1
    public var line: Int = 0

    public var body: CGRect { CGRect(x: x, y: ground - height, width: width, height: height) }
    /// 选中条和点击范围。
    public var band: CGRect { CGRect(x: x - leading, y: top, width: leading + span + trailing, height: bottom - top) }

    public init() {}
}

public struct LayoutMetrics: Sendable {
    public var maxWidth: CGFloat = 1_390
    /// “一天”最多占多高，放不下就上下滚。
    public var maxDayHeight: CGFloat = 620
    public var maxPieceHeight: CGFloat = 640
    public var edge: CGFloat = 36
    /// 图片在“一行”里的高度：从卷面上边一直到地平线。
    public var pictureHeight: CGFloat = 262
    public var maxPictureWidth: CGFloat = 470
    public var textTop: CGFloat = 30
    public var minTextHeight: CGFloat = 132
    public var foot: CGFloat = 56
    public var gap: CGFloat = 56
    public var nightGap: CGFloat = 156

    public init() {}
}

/// 三个距离各排一遍，中间状态逐帧插值。纯计算，不碰视图。
public struct ScrollLayout: Sendable {
    public private(set) var passages: [Passage]
    public let metrics: LayoutMetrics
    /// `places[stage][passage]`
    public private(set) var places: [[Placement]] = [[], [], []]
    /// 横向（一行、一件）或纵向（一天）的内容总长。
    public private(set) var extents: [CGFloat] = [0, 0, 0]
    public private(set) var rowGround: CGFloat = 0
    public private(set) var dayLines = 0

    public init(passages: [Passage], metrics: LayoutMetrics = .init()) {
        self.passages = passages
        self.metrics = metrics
        placeRow()
        placePiece()
        placeDay()
    }

    // MARK: 尺寸

    /// 极长的图：高是宽的三倍以上，只显示最上面一屏。
    public static func isTall(_ size: CGSize) -> Bool { size.height > size.width * 3 }

    /// 图片在各个距离下的大小。只缩小，从不放大。
    public func pictureSize(_ original: CGSize, stage: Stage) -> CGSize {
        let m = metrics
        func fit(_ width: CGFloat, _ height: CGFloat) -> CGSize {
            let k = min(1, width / original.width, height / original.height)
            return CGSize(width: (original.width * k).rounded(), height: (original.height * k).rounded())
        }
        if Self.isTall(original) {
            switch stage {
            case .day: return CGSize(width: 82, height: 116)
            case .row: return CGSize(width: 190, height: m.pictureHeight)
            case .piece: return CGSize(width: min(original.width, 900), height: min(original.height, m.maxPieceHeight - 40))
            }
        }
        switch stage {
        case .day: return original.height < 90 ? fit(original.width * 0.62, 116) : fit(196, 116)
        case .row: return fit(m.maxPictureWidth, m.pictureHeight)
        case .piece: return fit(min(1_080, m.maxWidth - 220), m.maxPieceHeight - 40)
        }
    }

    private func measure(_ passage: Passage, _ stage: Stage) -> Placement {
        var place = Placement()
        switch passage.size {
        case .text(let size, let day, let pieceScale, let piece):
            switch stage {
            case .day: place.scale = day
            case .row: place.scale = 1
            case .piece: place.scale = piece == nil ? min(pieceScale, (metrics.maxWidth - 260) / size.width, (metrics.maxPieceHeight - 60) / size.height) : 1
            }
            place.width = size.width * place.scale
            place.height = size.height * place.scale
            if stage == .piece, let piece { (place.width, place.height) = (piece.width, min(piece.height, metrics.maxPieceHeight - 60)) }
        case .image(let original):
            let size = pictureSize(original, stage: stage)
            (place.width, place.height) = (size.width, size.height)
            place.scale = [0.86, 1, 1.2][stage.rawValue]
        case .color:
            place.width = [64, 116, 420][stage.rawValue]
            place.scale = [0.86, 1, 1.2][stage.rawValue]
        }
        let aside = passage.asideWidth > 0 ? (passage.asideWidth + 16) * place.scale : 0
        place.span = max(place.width + aside, passage.captionWidth * (stage == .day ? 0.92 : 1))
        return place
    }

    // MARK: 三种排法

    private mutating func placeRow() {
        let m = metrics
        var row = passages.map { measure($0, .row) }
        let tallest = zip(passages, row).map { passage, place -> CGFloat in
            if case .color = passage.size { return 0 }
            // 占满高度的图片一直顶到卷面上边；其余上方留白。
            return place.height >= m.pictureHeight - 1 ? place.height : place.height + m.textTop
        }.max() ?? 0
        rowGround = max(tallest, m.minTextHeight + m.textTop).rounded(.up)
        var x = m.edge
        for index in row.indices {
            if index > 0 { x += passages[index].dayLabel == nil ? m.gap : m.nightGap }
            row[index].x = x
            row[index].ground = rowGround
            row[index].bottom = rowGround + m.foot
            row[index].leading = index == 0 ? m.edge : m.gap / 2
            row[index].trailing = m.gap / 2
            row[index].captionGap = 17
            if case .color = passages[index].size { row[index].height = rowGround }
            x += row[index].span
        }
        places[Stage.row.rawValue] = row
        extents[Stage.row.rawValue] = passages.isEmpty ? 0 : x + m.edge
    }

    private mutating func placePiece() {
        let m = metrics
        var piece = passages.map { measure($0, .piece) }
        var x: CGFloat = 0
        for index in piece.indices {
            let gap: CGFloat = 104
            if index > 0 { x += gap + (passages[index].dayLabel == nil ? 0 : 60) }
            piece[index].x = x
            piece[index].leading = gap / 2
            piece[index].trailing = gap / 2
            piece[index].captionGap = 22
            x += piece[index].span
        }
        places[Stage.piece.rawValue] = piece
        extents[Stage.piece.rawValue] = x
        _ = m
    }

    /// “一件”的地平线由眼前这几件决定，不是整卷最高的那件。
    public func pieceGround(around index: Int) -> CGFloat {
        let near = max(0, index - 1)...min(passages.count - 1, index + 1)
        guard !passages.isEmpty else { return 300 }
        let tallest = near.map { i -> CGFloat in
            if case .color = passages[i].size { return 0 }
            return places[Stage.piece.rawValue][i].height
        }.max() ?? 0
        return min(max(tallest + 40, 300), metrics.maxPieceHeight)
    }

    /// 同一条卷折成几行，隔夜另起一行。
    private mutating func placeDay() {
        let m = metrics
        var day = passages.map { measure($0, .day) }
        let left: CGFloat = 76, right = m.maxWidth - m.edge, gap: CGFloat = 40
        // 同一天的先尽量排满，定下行数；再在行数不变的前提下收窄，让各行长短接近，末行不剩孤零零一件。
        func wrap(_ range: Range<Int>, to limit: CGFloat) -> [[Int]] {
            var lines: [[Int]] = [], x = left
            for index in range {
                if lines.isEmpty || x + day[index].span > limit {
                    lines.append([])
                    x = left
                }
                lines[lines.count - 1].append(index)
                x += day[index].span + gap
            }
            return lines
        }
        var lines: [[Int]] = [], start = 0
        let nights = passages.indices.filter { $0 > 0 && passages[$0].dayLabel != nil } + [passages.count]
        for end in nights where end > start {
            var best = wrap(start..<end, to: right), limit = right
            // 条目很多时末行长短无所谓，也省得反复试。
            if best.count > 1, best.count <= 8 {
                while limit > right * 0.55 {
                    limit -= 24
                    let tighter = wrap(start..<end, to: limit)
                    if tighter.count > best.count { break }
                    best = tighter
                }
            }
            lines += best
            start = end
        }
        for (number, line) in lines.enumerated() {
            var x = left
            for index in line {
                day[index].x = x
                day[index].line = number
                x += day[index].span + gap
            }
        }
        var y: CGFloat = 0
        for (number, line) in lines.enumerated() {
            let tallest = line.map { index -> CGFloat in
                if case .color = passages[index].size { return 0 }
                return day[index].height
            }.max() ?? 0
            let ground = (y + (number == 0 ? 34 : 26) + max(tallest, 74)).rounded(), bottom = ground + 46
            for index in line {
                day[index].ground = ground
                day[index].top = y
                day[index].bottom = bottom
                day[index].leading = gap / 2
                day[index].trailing = gap / 2
                day[index].captionGap = 12
                if case .color = passages[index].size { day[index].height = ground - y }
            }
            y = bottom
        }
        dayLines = lines.count
        places[Stage.day.rawValue] = day
        extents[Stage.day.rawValue] = y + 12
    }

    // MARK: 卷面大小

    /// 内容少时卷面收窄，不留两大片空白。
    public func width(at stage: Stage, minimum: CGFloat) -> CGFloat {
        switch stage {
        case .row: min(max(extents[Stage.row.rawValue], minimum), metrics.maxWidth)
        case .day:
            min(max((places[Stage.day.rawValue].map { $0.x + $0.span }.max() ?? 0) + 76, minimum), metrics.maxWidth)
        case .piece: metrics.maxWidth
        }
    }

    public func height(at stage: Stage, around index: Int) -> CGFloat {
        switch stage {
        case .day: min(extents[Stage.day.rawValue], metrics.maxDayHeight)
        case .row: rowGround + metrics.foot
        case .piece: pieceGround(around: index) + 62
        }
    }

    /// 离某点最近的一段。“一天”里先找行。
    public func passage(at point: CGPoint, stage: Stage) -> Int? {
        let places = places[stage.rawValue]
        if let exact = places.firstIndex(where: { $0.band.contains(point) }) { return exact }
        let sameLine = places.indices.filter { stage != .day || (places[$0].top...places[$0].bottom).contains(point.y) }
        return sameLine.min { abs(places[$0].band.midX - point.x) - places[$0].band.width / 2 < abs(places[$1].band.midX - point.x) - places[$1].band.width / 2 }
    }

    /// “一天”里按上下键：去相邻一行里横向最近的那段。
    public func neighbor(of index: Int, lines delta: Int) -> Int? {
        let day = places[Stage.day.rawValue]
        guard day.indices.contains(index) else { return nil }
        let target = day[index].line + delta, middle = day[index].x + day[index].span / 2
        return day.indices.filter { day[$0].line == target }.min { abs(day[$0].x + day[$0].span / 2 - middle) < abs(day[$1].x + day[$1].span / 2 - middle) }
    }
}

// MARK: - 插值

public func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

extension Placement {
    /// 尺寸按比例插值，位置按直线插值，看起来才像镜头推拉。
    public static func blend(_ a: Placement, _ b: Placement, _ t: CGFloat) -> Placement {
        func ratio(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x > 0 && y > 0 ? x * pow(y / x, t) : mix(x, y, t) }
        var result = Placement()
        result.x = mix(a.x, b.x, t)
        result.ground = mix(a.ground, b.ground, t)
        result.top = mix(a.top, b.top, t)
        result.bottom = mix(a.bottom, b.bottom, t)
        result.width = ratio(a.width, b.width)
        result.height = ratio(a.height, b.height)
        result.span = ratio(a.span, b.span)
        result.leading = mix(a.leading, b.leading, t)
        result.trailing = mix(a.trailing, b.trailing, t)
        result.captionGap = mix(a.captionGap, b.captionGap, t)
        result.scale = ratio(a.scale, b.scale)
        result.line = t < 0.5 ? a.line : b.line
        return result
    }
}

/// 临界阻尼附近的弹簧，每帧推进一次。中途改目标会带着当前速度继续走。
public struct Spring: Sendable {
    public var value: CGFloat
    public var velocity: CGFloat = 0
    public var target: CGFloat

    public init(_ value: CGFloat) {
        self.value = value
        target = value
    }

    public var isSettled: Bool { abs(value - target) < 0.0004 * max(1, abs(target)) && abs(velocity) < 0.01 * max(1, abs(target)) }

    public mutating func snap(to value: CGFloat) {
        self.value = value
        target = value
        velocity = 0
    }

    /// `response` 约等于到位所需的秒数，`damping` 为 1 时没有回弹。
    public mutating func advance(_ dt: CGFloat, response: CGFloat, damping: CGFloat = 1) {
        let omega = 2 * .pi / response, steps = max(1, Int((dt / 0.002).rounded(.up))), h = dt / CGFloat(steps)
        for _ in 0..<steps {
            velocity += (omega * omega * (target - value) - 2 * damping * omega * velocity) * h
            value += velocity * h
        }
        if isSettled { snap(to: target) }
    }
}
