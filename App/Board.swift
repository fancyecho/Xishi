import AppKit
import ScrollCore

class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
}

/// 长卷本身：排布、远近、滚动、选择。铺满整块屏幕，卷面以外是透明的。
@MainActor
final class Board: FlippedView, HistorySurface {
    weak var surfaceDelegate: SurfaceDelegate?
    let library: Library
    let head = SearchHead()
    private let pill = StagePill()

    // 层次从后往前：影子、卷面（材质 + 颜色）、选中条、内容、搜索、控件。
    let stageView = FlippedView()
    private let clipView = FlippedView(), effect = NSVisualEffectView(), paper = FlippedView()
    private let dropShadow = CALayer(), tint = CALayer(), bar = CALayer(), hover = CALayer(), track = CALayer(), fade = CAGradientLayer(), rim = CALayer()
    private let emptyLabel = CALayer()

    private(set) var layout = ScrollLayout(passages: [])
    private var nodes: [Int64: PassageNode] = [:]
    private var typesets: [Int64: (row: Typeset, full: Typeset?)] = [:]
    private var theme = Theme.light

    private(set) var selected = 0
    private(set) var inner = 0
    private var zoom = Spring(1), rowOffset = Spring(0), dayOffset = Spring(0), pieceX = Spring(0), pieceGround = Spring(300), pieceScroll: CGFloat = 0
    private var widths = [Spring(600), Spring(600), Spring(600)], heights = [Spring(200), Spring(300), Spring(400)]
    private var headWidth: CGFloat = 0
    private var hovered: Int?
    private lazy var ticker = Ticker { [weak self] in self?.tick($0) }
    private var lastTick: CFTimeInterval = 0
    private var pinching = false
    private var pillTimer: Timer?
    private var words = TimeWords()
    private var pressed: (point: CGPoint, index: Int, wasSelected: Bool)?
    private var needsFullText: Set<Int64> = []

    /// 展开之后用户有没有动过。
    private var touched = false
    private var builtQuery = ""

    /// 还有文字没换成当前档位的清晰版本。
    private var behind = false

    /// 0 展开，1 收拢到选中的那一段。
    private var collapse: CGFloat = 0
    private var collapseStart: CFTimeInterval?
    private var collapseEnd: (() -> Void)?

    var field: QueryField { head.field }
    var leavesInPlace: Bool { false }
    func clearQuery() { head.clear() }
    func covers(_ point: CGPoint) -> Bool { panelFrame.insetBy(dx: -2, dy: -2).contains(convert(point, from: nil)) }
    func leave(taking: Bool, completion: @escaping () -> Void) { taking ? collapseToSelection(completion: completion) : completion() }
    var isShown = false
    var scale: CGFloat = 2

    init(library: Library) {
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(stageView)
        stageView.wantsLayer = true
        stageView.layer?.addSublayer(dropShadow)
        dropShadow.shadowColor = .black
        dropShadow.shadowOpacity = 0.34
        dropShadow.shadowRadius = 34
        dropShadow.shadowOffset = CGSize(width: 0, height: 22)
        stageView.addSubview(clipView)
        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = 18
        clipView.layer?.cornerCurve = .continuous
        clipView.layer?.masksToBounds = true
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        clipView.addSubview(effect)
        clipView.addSubview(paper)
        paper.wantsLayer = true
        for layer in [tint, bar, hover, track, emptyLabel] {
            Self.still(layer)
            paper.layer?.addSublayer(layer)
        }
        Self.still(rim)
        Self.still(dropShadow)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.actions = ["bounds": NSNull(), "position": NSNull(), "locations": NSNull(), "colors": NSNull(), "startPoint": NSNull(), "endPoint": NSNull()]
        paper.addSubview(head)
        head.field.surface = self
        clipView.addSubview(pill)
        pill.onPick = { [weak self] in self?.go(to: $0) }
        pill.alphaValue = 0
        rim.cornerRadius = 18
        rim.cornerCurve = .continuous
        rim.borderWidth = 0.5
        stageView.layer?.addSublayer(rim)
        rim.zPosition = 10
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityRole(.list)
        setAccessibilityLabel("复制过的内容")
        library.onChange = { [weak self] in self?.rebuild(arrived: $0) }
        library.onImage = { [weak self] in self?.pictureReady($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func still(_ layer: CALayer) {
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull(), "contents": NSNull(), "hidden": NSNull(), "shadowPath": NSNull(), "borderColor": NSNull(), "sublayers": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    func applyTheme() {
        theme = .current(for: effectiveAppearance)
        tint.backgroundColor = Palette.color(theme.plain.surface, alpha: Theme.surfaceOpacity)
        bar.backgroundColor = Palette.color(theme.selected.surface)
        hover.backgroundColor = Palette.color(theme.plain.ink, alpha: 0.055)
        rim.borderColor = theme.edgeDark
        dropShadow.shadowOpacity = theme.isDark ? 0.55 : 0.34
        head.apply(theme)
        nodes.values.forEach { $0.invalidate() }
        paint()
    }

    // MARK: - 数据到版面

    /// 地平线在屏幕上的高度。靠近时内容只向上长，退远才向下展开。
    private var horizon: CGFloat {
        docksToBottom ? (bounds.height - Self.dockMargin - LayoutMetrics().foot).rounded() : (bounds.height * 0.692).rounded()
    }

    /// 贴着屏幕底边展开，不挡正在看的内容；关掉则悬浮在中下，留出底部的输入框。
    var docksToBottom = true
    private static let dockMargin: CGFloat = 14

    private func metrics() -> LayoutMetrics {
        var m = LayoutMetrics()
        // 贴底时占满屏宽，一眼多看几件；超宽屏收在两千点以内，免得来回转头。
        m.maxWidth = max(480, docksToBottom ? min(2_000, bounds.width - 2 * Self.dockMargin) : min(1_390, bounds.width - 72)) - headWidth
        m.maxDayHeight = min(bounds.height * 0.65, horizon + m.foot - 56)
        m.maxPieceHeight = max(260, min(660, horizon - 52))
        return m
    }

    private func typeset(for clip: Clip) -> (row: Typeset, full: Typeset?)? {
        if let hit = typesets[clip.id] { return hit }
        guard let row = Typesetter.row(clip) else { return nil }
        let full = row.isTruncated ? Typesetter.piece(clip, fullText: clip.text, maxWidth: 860) : nil
        if full != nil, clip.characterCount > clip.text.count { needsFullText.insert(clip.id) }
        typesets[clip.id] = (row, full)
        return (row, full)
    }

    func rebuild(arrived: Clip?) {
        let keep = selectedClip?.id, wasAtStart = rowOffset.target < 1 && selected == 0
        let old = (index: selected, inner: inner), sameQuery = library.query == builtQuery, sawSelection = isSelectionInView
        builtQuery = library.query
        words = TimeWords()
        let groups = library.query.isEmpty ? Grouping.group(library.clips) : library.clips.map { [$0] }
        var passages: [Passage] = [], previous: Clip?
        for group in groups {
            let clip = group[0]
            var size = PassageSize.color
            if clip.hasPicture { size = .image(library.pointSize(of: clip)) } else if clip.kind != .color, let set = typeset(for: clip) {
                size = .text(CGSize(width: set.row.width, height: set.row.height), day: set.row.dayScale, pieceScale: set.row.pieceScale, piece: set.full.map { CGSize(width: $0.width, height: $0.height) })
            }
            var passage = Passage(clips: group, size: size, captionWidth: PassageNode.captionWidth(caption(for: clip)))
            if group.count > 1 {
                passage.asideWidth = (contents(of: group).map { SmallText.width($0, size: 13, weight: .semibold) }.max() ?? 0) + 4
            } else if case .image(let points) = size, ScrollLayout.isTall(points) {
                passage.asideWidth = 42
            }
            if let previous, words.days(from: previous.createdAt) != words.days(from: clip.createdAt) { passage.dayLabel = words.day(clip.createdAt) }
            previous = group.last
            passages.append(passage)
        }
        layout = ScrollLayout(passages: passages, metrics: metrics())

        let alive = Set(passages.map(\.id))
        if typesets.count > library.clips.count + 600 { let known = Set(library.clips.map(\.id)); typesets = typesets.filter { known.contains($0.key) } }
        for (id, node) in nodes where !alive.contains(id) {
            node.root.removeFromSuperlayer()
            nodes[id] = nil
        }
        for passage in passages {
            guard let node = nodes[passage.id] else { continue }
            // 换了种类或成册情况变了，图层结构不同，重做。
            if node.passage.clips.count != passage.clips.count || node.isPicture != passage.clips[0].hasPicture { node.root.removeFromSuperlayer(); nodes[passage.id] = nil } else { node.update(passage: passage); node.invalidate() }
        }

        selected = 0
        inner = 0
        // 刚展开、还没动过时，总是停在最新的一件上。
        let stays = touched && !(arrived != nil && wasAtStart)
        if stays, let keep, let index = passages.firstIndex(where: { $0.clips.contains { $0.id == keep } }) {
            selected = index
            inner = passages[index].clips.firstIndex { $0.id == keep } ?? 0
        } else if stays, sameQuery, !passages.isEmpty {
            // 选中的那件被删了：停在原来的位置，接着删的就是相邻那件，而不是跳回最新的。
            selected = min(old.index, passages.count - 1)
            inner = min(old.inner, passages[selected].clips.count - 1)
        }
        // 新东西从左边进来，把旧的推开；没停在开头时不打扰正在看的位置。
        if arrived != nil, isShown, !passages.isEmpty, library.query.isEmpty {
            let shift = passages.count > 1 ? layout.places[Stage.row.rawValue][1].x - layout.metrics.edge : 0
            rowOffset.value += shift
            if !wasAtStart { rowOffset.target += shift }
        }
        layoutDays()
        // 正在翻看别处时，加载更多、识别完文字之类的重排不能把人拽回选中的那件。
        retarget(animated: isShown, follow: sawSelection || !sameQuery || !touched)
        paint()
        if !isShown { AppIcons.shared.prepare(library.clips) }
    }

    private func caption(for clip: Clip) -> String {
        if !library.query.isEmpty, let ocr = clip.recognizedText, let line = ocr.split(separator: "\n").first(where: { line in
            library.query.lowercased().split(separator: " ").contains { line.lowercased().contains($0) }
        }) { return "图中有“\(line.count > 14 ? line.prefix(13) + "…" : line)”" }
        return words.short(clip.createdAt)
    }

    private func contents(of clips: [Clip]) -> [String] { Grouping.contents(of: clips) { words.clock($0) } }

    func pictureReady(_ id: Int64) {
        guard let node = nodes.values.first(where: { $0.passage.clips.contains { $0.id == id } }) else { return }
        node.invalidate()
        // 裁掉透明阴影后尺寸可能变了，重排一次。
        if case .image(let old) = node.passage.size, let clip = node.passage.clips.first, clip.id == id {
            let now = library.pointSize(of: clip)
            if abs(now.width - old.width) > 1 || abs(now.height - old.height) > 1 { rebuild(arrived: nil); return }
        }
        paint()
    }

    // MARK: - 选择

    var selectedClip: Clip? {
        guard layout.passages.indices.contains(selected) else { return nil }
        let clips = layout.passages[selected].clips
        return clips[min(inner, clips.count - 1)]
    }

    var stage: Stage { Stage(rawValue: Int(min(max(zoom.target.rounded(), 0), 2))) ?? .row }

    func select(_ index: Int, inner newInner: Int = 0, follow: Bool = true) {
        guard layout.passages.indices.contains(index) else { return }
        touched = true
        if index != selected || newInner != inner { pieceScroll = 0 }
        selected = index
        inner = min(max(newInner, 0), layout.passages[index].clips.count - 1)
        if follow { retarget(animated: isShown) }
        if index > layout.passages.count - 40 { surfaceDelegate?.surfaceWantsMore() }
        if stage == .piece { loadFullText() }
        paint()
        announce()
    }

    /// 左右键按时间走；一册截图里先走完册内各张。
    func step(_ delta: Int) {
        guard !layout.passages.isEmpty else { return }
        let count = layout.passages[selected].clips.count
        if (0..<count).contains(inner + delta) { select(selected, inner: inner + delta); return }
        let next = selected + delta
        guard layout.passages.indices.contains(next) else { return }
        select(next, inner: delta > 0 ? 0 : layout.passages[next].clips.count - 1)
    }

    func stepLine(_ delta: Int) {
        guard layout.passages.indices.contains(selected) else { return }
        switch stage {
        case .day: if let next = layout.neighbor(of: selected, lines: delta) { select(next) }
        case .piece where (nodes[layout.passages[selected].id]?.pieceOverflow ?? 0) > 0: scrollPiece(by: CGFloat(delta) * 120)
        default:
            let count = layout.passages.isEmpty ? 0 : layout.passages[selected].clips.count
            if (0..<count).contains(inner + delta) { select(selected, inner: inner + delta) }
        }
    }

    func selectEdge(last: Bool) { if !layout.passages.isEmpty { select(last ? layout.passages.count - 1 : 0) } }

    /// 屏幕上从左数第几件，给 ⌘1 到 ⌘9 用。
    func visibleClip(number: Int) -> Clip? {
        let shown = visible(at: stage).filter { bandInPaper($0).map { $0.minX >= headWidth - 4 && $0.maxX <= panelSize.width + 4 } ?? false }
        guard shown.indices.contains(number - 1) else { return nil }
        select(shown[number - 1], follow: false)
        return selectedClip
    }

    func go(to stage: Stage) {
        zoom.target = CGFloat(stage.rawValue)
        pieceScroll = 0
        if stage == .piece { loadFullText() }
        retarget(animated: true)
        if reduceMotion { zoom.snap(to: zoom.target) }
        wake()
    }

    func zoomBy(_ delta: Int) { go(to: Stage(rawValue: min(max(stage.rawValue + delta, 0), 2)) ?? .row) }

    /// 空格：系统截图回到原处，其余内容放大看，再按一次退回。
    func space() {
        guard let clip = selectedClip else { return }
        if stage != .piece, clip.isScreenshot, clip.screenRect != nil, let picture = library.picture(for: clip, level: 1), let frame = frameOnScreen(of: selected) {
            surfaceDelegate?.surface(returnToPlace: clip, picture: picture.image, from: frame)
        } else {
            go(to: stage == .piece ? .row : .piece)
        }
    }

    func take(plainText: Bool) { if let clip = selectedClip { surfaceDelegate?.surface(take: clip, plainText: plainText) } }
    func pinSelected() { if let clip = selectedClip { surfaceDelegate?.surface(togglePin: clip) } }
    func deleteSelected() { if let clip = selectedClip { surfaceDelegate?.surface(delete: clip) } }

    private func loadFullText() {
        guard let clip = selectedClip, needsFullText.contains(clip.id) else { return }
        needsFullText.remove(clip.id)
        Task {
            guard let payloads = try? await library.store.payloads(for: clip.id), let text = PasteboardWriter.plainText(clip, payloads: payloads),
                  let full = Typesetter.piece(clip, fullText: text, maxWidth: 860), let row = typesets[clip.id]?.row else { return }
            typesets[clip.id] = (row, full)
            nodes[clip.id]?.root.removeFromSuperlayer()
            nodes[clip.id] = nil
            rebuild(arrived: nil)
        }
    }

    // MARK: - 目标位置

    private var viewWidth: CGFloat { max(1, widths[1].target - headWidth) }
    private var rowLimit: CGFloat { max(0, layout.extents[1] - viewWidth) }
    private var dayLimit: CGFloat { max(0, layout.extents[0] - heights[0].target) }

    /// 选中的那件是不是就在眼前。
    private var isSelectionInView: Bool {
        guard layout.passages.indices.contains(selected) else { return true }
        switch stage {
        case .day: let p = layout.places[0][selected]; return p.bottom > dayOffset.value && p.top < dayOffset.value + heights[0].value
        case .row: let p = layout.places[1][selected]; return p.band.maxX > rowOffset.value && p.band.minX < rowOffset.value + viewWidth
        case .piece: return true
        }
    }

    private func retarget(animated: Bool, follow: Bool = true) {
        let minimum: CGFloat = headWidth > 0 ? 520 : 480
        for stage in Stage.allCases {
            let width = headWidth + layout.width(at: stage, minimum: minimum - headWidth)
            let height = layout.passages.isEmpty ? 218 : layout.height(at: stage, around: selected)
            widths[stage.rawValue].target = width
            heights[stage.rawValue].target = height
        }
        guard !layout.passages.isEmpty else { return finish(animated) }
        guard follow else {
            rowOffset.target = min(max(rowOffset.target, 0), rowLimit)
            dayOffset.target = min(max(dayOffset.target, 0), dayLimit)
            return finish(animated)
        }

        let row = layout.places[1][selected]
        // 已经完整可见就不动；否则只挪到露出下一件的一角。
        let peek: CGFloat = 96, left = row.band.minX - (selected == 0 ? 0 : peek), right = row.band.maxX + (selected == layout.passages.count - 1 ? 0 : peek)
        if row.band.minX < rowOffset.target - 0.5 { rowOffset.target = left } else if row.band.maxX > rowOffset.target + viewWidth + 0.5 { rowOffset.target = min(right - viewWidth, row.band.minX) }
        rowOffset.target = min(max(rowOffset.target, 0), rowLimit)

        let day = layout.places[0][selected]
        if day.top < dayOffset.target { dayOffset.target = day.top } else if day.bottom > dayOffset.target + heights[0].target { dayOffset.target = day.bottom - heights[0].target + 12 }
        dayOffset.target = min(max(dayOffset.target, 0), dayLimit)

        let piece = layout.places[2][selected]
        pieceX.target = piece.x + piece.span / 2 - (widths[2].target - headWidth) / 2
        pieceGround.target = layout.pieceGround(around: selected)
        finish(animated)
    }

    private func finish(_ animated: Bool) {
        if !animated || reduceMotion {
            rowOffset.snap(to: rowOffset.target)
            dayOffset.snap(to: dayOffset.target)
            pieceX.snap(to: pieceX.target)
            pieceGround.snap(to: pieceGround.target)
            for i in 0..<3 { widths[i].snap(to: widths[i].target); heights[i].snap(to: heights[i].target) }
        }
        wake()
    }

    // MARK: - 每一帧

    private func wake() {
        guard isShown, !ticker.isRunning else { return }
        lastTick = 0
        ticker.start(on: self)
    }

    private func tick(_ now: CFTimeInterval) {
        let dt = lastTick == 0 ? 1.0 / 60 : min(now - lastTick, 1.0 / 20)
        lastTick = now
        let busy = advance(CGFloat(dt))
        if let start = collapseStart {
            let progress = min(1, (CACurrentMediaTime() - start) / 0.17)
            collapse = 1 - pow(1 - CGFloat(progress), 3)
            if progress >= 1 { collapseStart = nil; let done = collapseEnd; collapseEnd = nil; paint(); done?(); return }
        }
        paint()
        if !busy, !behind, collapseStart == nil { stopTicking() }
    }

    /// 推进所有弹簧，返回还有没有在动的。
    @discardableResult
    func advance(_ dt: CGFloat) -> Bool {
        if !pinching { zoom.advance(dt, response: 0.3, damping: 0.94) }
        rowOffset.advance(dt, response: 0.2)
        dayOffset.advance(dt, response: 0.2)
        pieceX.advance(dt, response: 0.24)
        pieceGround.advance(dt, response: 0.24)
        for i in 0..<3 { widths[i].advance(dt, response: 0.22); heights[i].advance(dt, response: 0.22) }
        return pinching || !(zoom.isSettled && rowOffset.isSettled && dayOffset.isSettled && pieceX.isSettled && pieceGround.isSettled && widths.allSatisfy(\.isSettled) && heights.allSatisfy(\.isSettled))
    }

    /// 出图时把远近停在中间某处。
    func freeze(zoom value: CGFloat) { zoom.snap(to: value); paint() }

    var isAtRest: Bool { !pinching && zoom.isSettled }
    var scrollTarget: CGFloat { rowOffset.target }

    func measureScroll(by delta: CGFloat) { touched = true; rowOffset.snap(to: min(rowOffset.value + delta, rowLimit)); paint() }

    private func stopTicking() { ticker.stop() }

    private struct Camera { var low: Stage, t: CGFloat, z: CGFloat }
    private var camera: Camera {
        let z = min(max(zoom.value, -0.1), 2.1), low = min(max(Int(z.rounded(.down)), 0), 1)
        return Camera(low: Stage(rawValue: low)!, t: z - CGFloat(low), z: z)
    }

    private var panelSize: CGSize {
        let c = camera, a = c.low.rawValue
        return CGSize(width: mix(widths[a].value, widths[a + 1].value, c.t), height: mix(heights[a].value, heights[a + 1].value, c.t))
    }

    private func panelTop(_ stage: Stage) -> CGFloat {
        switch stage {
        case .day: max(44, horizon + layout.metrics.foot - heights[0].value)
        case .row: horizon + layout.metrics.foot - heights[1].value
        case .piece: horizon - pieceGround.value
        }
    }

    /// 卷面在整块屏幕里的位置。
    var panelFrame: CGRect {
        let c = camera, size = panelSize, top = mix(panelTop(c.low), panelTop(Stage(rawValue: c.low.rawValue + 1)!), c.t)
        return CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: top.rounded(), width: size.width.rounded(), height: size.height.rounded())
    }

    /// 某一段在某个距离下的位置，已经扣掉滚动。
    private func place(_ index: Int, _ stage: Stage) -> Placement {
        var p = layout.places[stage.rawValue][index]
        switch stage {
        case .day:
            p.ground -= dayOffset.value
            p.top -= dayOffset.value
            p.bottom -= dayOffset.value
        case .row:
            p.x -= rowOffset.value
            p.bottom = heights[1].value
        case .piece:
            p.x -= pieceX.value
            p.ground = pieceGround.value
            p.bottom = heights[2].value
            if case .color = layout.passages[index].size { p.height = p.ground }
        }
        return p
    }

    private func current(_ index: Int) -> Placement {
        let c = camera, a = place(index, c.low), b = place(index, Stage(rawValue: c.low.rawValue + 1)!)
        var p = Placement.blend(a, b, c.t)
        // 退远像镜头后退：以选中的一段为中心，别的行本来就在上下方，随镜头进来。
        // 只有眼下看得见、却要折到别的行去的那一两段，才先落下、再横移。
        if c.low == .day, index != selected, layout.places[0].indices.contains(selected), layout.places[0][index].line != layout.places[0][selected].line {
            let m0 = place(selected, .day), m1 = place(selected, .row), mx = mix(m0.x, m1.x, c.t), my = mix(m0.ground, m1.ground, c.t)
            let back = 1 - c.t, magnify = 1.8 * pow(1 / 1.8, min(max(back, 0), 1.2))
            let cx = mx + (a.x - m0.x) * magnify, cy = my + (a.ground - m0.ground) * magnify
            let seen = b.x + b.span > 0 && b.x < widths[1].value
            func smooth(_ x: CGFloat) -> CGFloat { let v = min(max(x, 0), 1); return v * v * (3 - 2 * v) }
            p.x = seen ? mix(b.x, cx, smooth((back - 0.3) / 0.7)) : cx
            let y = seen ? mix(my, cy, smooth(back / 0.45)) : cy
            p.top += y - p.ground
            p.bottom += y - p.ground
            p.ground = y
        }
        if case .color = layout.passages[index].size { p.height = p.ground - p.top }
        return p
    }

    /// 某个距离下眼前有哪些段。条目按顺序排列，二分就够。
    private func visible(at stage: Stage, margin: CGFloat = 0) -> [Int] {
        let places = layout.places[stage.rawValue]
        guard !places.isEmpty else { return [] }
        func firstIndex(_ passes: (Placement) -> Bool) -> Int {
            var low = 0, high = places.count
            while low < high { let middle = (low + high) / 2; if passes(places[middle]) { high = middle } else { low = middle + 1 } }
            return low
        }
        let lower: Int, upper: Int
        switch stage {
        case .day:
            let y = dayOffset.value
            lower = firstIndex { $0.bottom > y - margin }
            upper = firstIndex { $0.top > y + heights[0].value + margin }
        case .row, .piece:
            let x = stage == .row ? rowOffset.value : pieceX.value, width = widths[stage.rawValue].value - headWidth
            lower = firstIndex { $0.band.maxX > x - margin }
            upper = firstIndex { $0.band.minX > x + width + margin }
        }
        return lower < upper ? Array(lower..<upper) : []
    }

    func paint() {
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let c = camera
        var frame = panelFrame
        let paperOrigin = frame.origin
        if collapse > 0, !layout.passages.isEmpty {
            let band = current(selected).band.offsetBy(dx: frame.minX + headWidth, dy: frame.minY)
            frame = CGRect(x: mix(frame.minX, band.minX, collapse), y: mix(frame.minY, band.minY, collapse), width: mix(frame.width, band.width, collapse), height: mix(frame.height, band.height, collapse))
        }
        let whole = CGRect(origin: .zero, size: panelSize)
        stageView.frame = bounds
        dropShadow.frame = frame
        dropShadow.shadowPath = CGPath(roundedRect: dropShadow.bounds, cornerWidth: 18, cornerHeight: 18, transform: nil)
        rim.frame = frame.insetBy(dx: -0.5, dy: -0.5)
        clipView.frame = frame
        effect.frame = clipView.bounds
        // 收拢时内容留在原地，只有卷面的左右边在走。
        paper.frame = CGRect(x: paperOrigin.x - frame.minX, y: paperOrigin.y - frame.minY, width: whole.width, height: whole.height)
        tint.frame = whole
        track.frame = CGRect(x: headWidth, y: 0, width: whole.width - headWidth, height: whole.height)

        var shown = Set(visible(at: c.low)).union(c.t > 0.001 ? visible(at: Stage(rawValue: c.low.rawValue + 1)!) : [])
        if c.t < 0.001 { shown = Set(visible(at: c.low)) } else if c.t > 0.999 { shown = Set(visible(at: Stage(rawValue: c.low.rawValue + 1)!)) }
        let resting = c.t < 0.001 || c.t > 0.999
        let textStage = Stage(rawValue: Int(min(max(resting ? c.z.rounded() : c.z.rounded(.up), 0), 2)))!

        var alive: Set<Int64> = []
        // 换档要按新的大小重画文字。一帧最多补三件，选中的先补，其余先用旧图撑着，免得动画开头卡一下。
        var budget = isShown ? 3 : Int.max
        behind = false
        for index in shown.sorted(by: { abs($0 - selected) < abs($1 - selected) }) {
            let passage = layout.passages[index], node = self.node(for: passage)
            alive.insert(passage.id)
            let isSelected = index == selected, which = isSelected ? inner : 0
            node.pieceHeight = layout.metrics.maxPieceHeight - 60
            let clip = passage.clips[min(which, passage.clips.count - 1)]
            var dressStage = textStage
            if let worn = node.wornStage, worn != textStage {
                if budget > 0 { budget -= 1 } else { dressStage = worn; behind = true }
            }
            node.dress(.init(selected: isSelected, stage: dressStage, current: which, query: library.query, theme: theme, time: caption(for: clip), scale: scale, pieceOffset: isSelected ? pieceScroll : 0),
                       library: library, words: words, contents: passage.clips.count > 1 ? contents(of: passage.clips) : [])
            node.place(current(index), stage: c.z, pieceOffset: isSelected ? pieceScroll : 0)
            node.root.isHidden = false
        }
        for (id, node) in nodes where !alive.contains(id) { node.root.isHidden = true }
        paintDays(shown, camera: c)

        if layout.passages.indices.contains(selected) {
            bar.isHidden = false
            bar.frame = current(selected).band.offsetBy(dx: headWidth, dy: 0)
        } else {
            bar.isHidden = true
        }
        if let hovered, hovered != selected, shown.contains(hovered), collapse == 0 {
            hover.isHidden = false
            hover.frame = current(hovered).band.offsetBy(dx: headWidth, dy: 0)
        } else {
            hover.isHidden = true
        }
        paintFade(camera: c)
        head.place(ground: whole.height - layout.metrics.foot - (c.z > 1 ? 6 * (c.z - 1) : 0), width: headWidth, height: whole.height)
        paintEmpty(in: whole)
        pill.place(in: clipView.bounds, stage: stage)
        pill.isHidden = collapse > 0
    }

    private func node(for passage: Passage) -> PassageNode {
        if let node = nodes[passage.id] { return node }
        let set = passage.clips[0].hasPicture || passage.clips[0].kind == .color ? nil : typeset(for: passage.clips[0])
        let node = PassageNode(passage: passage, typeset: set?.row, full: set?.full)
        nodes[passage.id] = node
        track.addSublayer(node.root)
        // 离得远的不留着。
        if nodes.count > 160 {
            let near = Set(layout.passages[max(0, selected - 60)...min(layout.passages.count - 1, selected + 60)].map(\.id))
            for (id, old) in nodes where old.root.isHidden && !near.contains(id) { old.root.removeFromSuperlayer(); nodes[id] = nil }
        }
        return node
    }

    /// 边缘淡出，说明后面还有：横着看是左右，“一天”里是上下。
    private func paintFade(camera c: Camera) {
        let size = track.bounds.size, isDay = c.z < 0.5
        guard size.width > 0, size.height > 0 else { track.mask = nil; return }
        let strength = isDay ? 1 - 2 * max(0, c.z) : min(1, 2 * c.z - 1), reach: CGFloat = isDay ? 40 : 30
        let length = isDay ? size.height : size.width
        let offset = isDay ? dayOffset.value : c.z > 1.5 ? pieceX.value : rowOffset.value, extent = layout.extents[isDay ? 0 : c.z > 1.5 ? 2 : 1]
        let before = min(1, max(0, offset) / 30) * strength, after = min(1, max(0, extent - offset - length) / 30) * strength
        guard before > 0.001 || after > 0.001 else { track.mask = nil; return }
        fade.startPoint = isDay ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0, y: 0.5)
        fade.endPoint = isDay ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 1, y: 0.5)
        fade.frame = track.bounds
        fade.colors = [CGColor(gray: 0, alpha: 1 - before), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1 - after)]
        fade.locations = [0, NSNumber(value: reach / length), NSNumber(value: 1 - reach / length), 1]
        if track.mask == nil { track.mask = fade }
    }

    // MARK: 日期

    private var dayLayers: [Int: CALayer] = [:]

    private func layoutDays() {
        dayLayers.values.forEach { $0.removeFromSuperlayer() }
        dayLayers = [:]
    }

    private func paintDays(_ shown: Set<Int>, camera c: Camera) {
        guard library.query.isEmpty else { dayLayers.values.forEach { $0.isHidden = true }; return }
        for (index, layer) in dayLayers where !shown.contains(index) { layer.isHidden = true }
        for index in shown {
            guard let label = layout.passages[index].dayLabel else { continue }
            let layer = dayLayers[index] ?? {
                let layer = CALayer()
                Self.still(layer)
                track.addSublayer(layer)
                dayLayers[index] = layer
                return layer
            }()
            layer.isHidden = false
            if layer.name != "\(label)\(theme.isDark)", let (image, size) = VerticalText.image(label, color: Palette.color(theme.plain.soft), scale: scale) {
                layer.contents = image
                layer.bounds = CGRect(origin: .zero, size: size)
                layer.name = "\(label)\(theme.isDark)"
            }
            let p = current(index), size = layer.bounds.size
            let row = p.x - p.leading - (layout.metrics.nightGap - layout.metrics.gap) / 2, day: CGFloat = 40
            layer.frame = CGRect(x: mix(day, row, min(max(c.z, 0), 1)) - size.width / 2, y: p.ground - size.height + 3, width: size.width, height: size.height)
        }
    }

    // MARK: 空

    private var emptyText = ""
    private func paintEmpty(in whole: CGRect) {
        emptyLabel.isHidden = !layout.passages.isEmpty
        guard layout.passages.isEmpty else { return }
        let text = library.query.isEmpty ? "复制点什么，它会出现在这里。" : "没有找到"
        if emptyText != text + "\(theme.isDark)" {
            let set = Typeset(line: Typesetter.display(text, size: 30), size: 30)
            emptyLabel.contents = set.image(scale: scale, palette: Palette(surface: theme.plain.surface, ink: theme.plain.soft, soft: theme.plain.soft))
            emptyLabel.bounds = CGRect(x: 0, y: 0, width: set.width + 16, height: set.height + 28)
            emptyText = text + "\(theme.isDark)"
        }
        let size = emptyLabel.bounds.size
        emptyLabel.frame = CGRect(x: headWidth + 28, y: whole.height - layout.metrics.foot - size.height + 18, width: size.width, height: size.height)
    }

    // MARK: - 开合

    /// 面板显示之前调用：内容在看不见的时候就排好。
    func prepare(size: CGSize, scale: CGFloat) {
        self.scale = scale
        frame = CGRect(origin: .zero, size: size)
        layoutSubtreeIfNeeded()
        collapse = 0
        collapseStart = nil
        hovered = nil
        zoom.snap(to: 1)
        rowOffset.snap(to: 0)
        dayOffset.snap(to: 0)
        selected = 0
        inner = 0
        pieceScroll = 0
        setHead(0)
        head.clear()
        theme = .current(for: effectiveAppearance)
        applyTheme()
        touched = false
        pinching = false
        rebuild(arrived: nil)
        let first = visible(at: .row, margin: 400).flatMap { layout.passages[$0].clips }
        Task { await library.preload(first) }
    }

    func appear() {
        isShown = true
        pill.alphaValue = 0
        guard !reduceMotion, let layer = stageView.layer else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = 10
        rise.toValue = 0
        let show = CABasicAnimation(keyPath: "opacity")
        show.fromValue = 0.2
        show.toValue = 1
        for animation in [rise, show] {
            animation.duration = 0.11
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        }
        layer.add(rise, forKey: "rise")
        layer.add(show, forKey: "show")
    }

    /// 取走：长卷从两端向选中的一段收拢。
    func collapseToSelection(completion: @escaping () -> Void) {
        guard !reduceMotion, !layout.passages.isEmpty else { completion(); return }
        collapseStart = CACurrentMediaTime()
        collapseEnd = completion
        wake()
    }

    func disappear() {
        isShown = false
        stopTicking()
        collapse = 0
        collapseStart = nil
        collapseEnd = nil
        // 收起时就清掉搜索，下次展开的第一帧才是完整的历史。
        if !library.query.isEmpty { library.search("") }
    }

    // MARK: - 搜索

    func queryChanged(_ text: String, composing: Bool) {
        let active = !text.isEmpty || composing
        setHead(active ? head.wantedWidth : 0)
        if !composing { library.search(text) }
        if layout.metrics.maxWidth != metrics().maxWidth { rebuild(arrived: nil) } else { retarget(animated: isShown); paint() }
    }

    private func setHead(_ width: CGFloat) { headWidth = width }

    func setCount(_ text: String) { head.setCount(text) }

    // MARK: - 指针

    private func bandInPaper(_ index: Int) -> CGRect? {
        guard layout.passages.indices.contains(index) else { return nil }
        return current(index).band.offsetBy(dx: headWidth, dy: 0)
    }

    private func index(at point: CGPoint) -> Int? {
        let frame = panelFrame
        guard frame.contains(point), point.x - frame.minX > headWidth else { return nil }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        let near = visible(at: stage, margin: 40)
        if let hit = near.first(where: { bandInPaper($0)?.contains(local) == true }) { return hit }
        return near.min { distance($0, local) < distance($1, local) }
    }

    private func distance(_ index: Int, _ point: CGPoint) -> CGFloat {
        guard let band = bandInPaper(index) else { return .infinity }
        return max(0, band.minX - point.x, point.x - band.maxX) + 3 * max(0, band.minY - point.y, point.y - band.maxY)
    }

    /// 内容（不含留白）在屏幕坐标里的位置，归位和拖出从这里起飞。
    func frameOnScreen(of index: Int) -> CGRect? {
        guard layout.passages.indices.contains(index), let window else { return nil }
        let frame = panelFrame, body = current(index).body.offsetBy(dx: frame.minX + headWidth, dy: frame.minY)
        return window.convertToScreen(convert(body, to: nil))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard panelFrame.contains(local) else { return nil }
        if pill.alphaValue > 0.5, let hit = pill.hitTest(clipView.convert(local, from: self)) { return hit }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), next = index(at: point)
        if next != hovered { hovered = next; paint() }
        if panelFrame.contains(point) { showPill() }
    }

    override func mouseExited(with event: NSEvent) { hovered = nil; paint() }

    private func showPill() {
        pillTimer?.invalidate()
        if pill.alphaValue < 1 { NSAnimationContext.runAnimationGroup { $0.duration = 0.12; pill.animator().alphaValue = 1 } }
        pillTimer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.hidePill() } }
    }

    func hidePill() {
        pillTimer?.invalidate()
        guard pill.alphaValue > 0 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; pill.animator().alphaValue = 0 }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = index(at: point) else { return }
        pressed = (point, index, index == selected)
        // 按下就选中，不等双击判定。
        if index != selected { select(index, follow: false) }
        if let clip = selectedClip { library.prepareFullText(of: clip) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed else { return }
        if event.clickCount >= 2 || pressed.wasSelected { take(plainText: event.modifierFlags.contains(.shift)) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, let clip = selectedClip else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - pressed.point.x, point.y - pressed.point.y) > 4, let items = surfaceDelegate?.surface(dragItemsFor: clip), !items.isEmpty else { return }
        self.pressed = nil
        let frame = panelFrame, body = current(selected).body.offsetBy(dx: frame.minX + headWidth, dy: frame.minY)
        for item in items { item.setDraggingFrame(dragFrame(body, around: point), contents: snapshot(of: selected)) }
        beginDraggingSession(with: items, event: event, source: self)
    }

    private func dragFrame(_ body: CGRect, around point: CGPoint) -> CGRect {
        let k = min(1, 240 / max(body.width, body.height))
        return CGRect(x: point.x - (point.x - body.minX) * k, y: point.y - (point.y - body.minY) * k, width: body.width * k, height: body.height * k)
    }

    private func snapshot(of index: Int) -> NSImage? {
        let clip = layout.passages[index].clips[index == selected ? inner : 0]
        if let picture = library.picture(for: clip, level: 0) { return NSImage(cgImage: picture.image, size: .zero) }
        guard let set = typesets[clip.id]?.row, let image = set.image(scale: scale, palette: theme.plain) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = index(at: convert(event.locationInWindow, from: nil)) else { return nil }
        select(index, follow: false)
        guard let clip = selectedClip else { return nil }
        return ClipMenu.make(for: clip, on: self)
    }

    // MARK: - 触控板

    override func scrollWheel(with event: NSEvent) {
        touched = true
        // 一旦开始缩放，就算中途松开 ⌃，这一次手势也按缩放走完，否则永远停在两档之间。
        if event.modifierFlags.contains(.control) || (pinching && event.phase != []) {
            guard event.phase != .mayBegin, event.momentumPhase == [] else { return }
            pinch(event.scrollingDeltaY * 0.012, ended: event.phase == .ended || event.phase == .cancelled || event.phase == [])
            return
        }
        let precise = event.hasPreciseScrollingDeltas, step: CGFloat = precise ? 1 : 34
        let dx = event.scrollingDeltaX * step, dy = event.scrollingDeltaY * step
        let main = abs(dx) > abs(dy) ? dx : dy
        switch stage {
        case .day: glide(&dayOffset, by: -dy, limit: dayLimit, event: event)
        case .row: glide(&rowOffset, by: -main, limit: rowLimit, event: event)
        case .piece:
            if abs(dy) >= abs(dx) { scrollPiece(by: -dy) } else { swipePiece(by: -dx, event: event) }
        }
        if rowOffset.value > layout.extents[1] - viewWidth * 3 { surfaceDelegate?.surfaceWantsMore() }
        hovered = index(at: convert(event.locationInWindow, from: nil))
        paint()
        wake()
    }

    /// 一比一跟手；越过两端时越拉越沉，松手弹回。
    private func glide(_ spring: inout Spring, by delta: CGFloat, limit: CGFloat, event: NSEvent) {
        let outside = spring.value < 0 || spring.value > limit
        if !event.hasPreciseScrollingDeltas {
            spring.target = min(max(spring.target + delta, 0), limit)
            return
        }
        if outside, event.momentumPhase != [] { spring.target = min(max(spring.value, 0), limit); return }
        let next = spring.value + (outside ? delta * 0.35 : delta)
        spring.value = next
        spring.velocity = 0
        spring.target = event.phase == .ended || event.phase == .cancelled || event.momentumPhase != [] ? min(max(next, 0), limit) : next
        if event.phase == [], event.momentumPhase == [] { spring.target = min(max(next, 0), limit) }
    }

    private func scrollPiece(by delta: CGFloat) {
        guard layout.passages.indices.contains(selected), let node = nodes[layout.passages[selected].id] else { return }
        pieceScroll = min(max(pieceScroll + delta, 0), node.pieceOverflow)
        paint()
    }

    private func swipePiece(by delta: CGFloat, event: NSEvent) {
        guard event.momentumPhase == [] else { return }
        if event.phase == .ended || event.phase == .cancelled { retarget(animated: true); return }
        pieceX.value += delta
        pieceX.velocity = 0
        let middle = pieceX.value + (widths[2].value - headWidth) / 2
        if let nearest = layout.places[2].indices.min(by: { abs(layout.places[2][$0].x + layout.places[2][$0].span / 2 - middle) < abs(layout.places[2][$1].x + layout.places[2][$1].span / 2 - middle) }), nearest != selected { select(nearest) }
        // 手还按着就跟着手走，松开才落到最近的一件。
        if event.phase != [] { pieceX.target = pieceX.value } else { retarget(animated: true) }
    }

    override func magnify(with event: NSEvent) { pinch(event.magnification * 1.25, ended: event.phase == .ended || event.phase == .cancelled) }

    private func pinch(_ delta: CGFloat, ended: Bool) {
        touched = true
        if !pinching, let hovered, delta > 0 { select(hovered, follow: false) }
        pinching = !ended
        let beyond = zoom.value < 0 || zoom.value > 2
        zoom.value = min(max(zoom.value + delta * (beyond ? 0.25 : 1), -0.1), 2.1)
        zoom.velocity = 0
        // 松手落到最近的一档；朝哪边捏得多就偏向哪边。
        zoom.target = min(max((zoom.value + (delta > 0 ? 0.14 : delta < 0 ? -0.14 : 0)).rounded(), 0), 2)
        if zoom.value > 1.2 { loadFullText() }
        retarget(animated: true)
        paint()
        wake()
    }

    // MARK: - 旁白

    private func announce() {
        guard isShown, let clip = selectedClip else { return }
        Spoken.announce(spoken(clip))
    }

    private func spoken(_ clip: Clip) -> String { Spoken.words(for: clip, time: words) }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityChildren() -> [Any]? {
        visible(at: stage).compactMap { index in
            guard let window, let band = bandInPaper(index) else { return nil }
            let frame = panelFrame, clip = layout.passages[index].clips[index == selected ? inner : 0]
            let element = NSAccessibilityElement.element(withRole: .staticText, frame: window.convertToScreen(convert(band.offsetBy(dx: frame.minX, dy: frame.minY), to: nil)), label: spoken(clip), parent: self) as! NSAccessibilityElement
            element.setAccessibilitySelected(index == selected)
            return element
        } + [head.field]
    }
}

extension Board: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard let window, window.alphaValue > 0 else { return }
        // 拖出卷面后让开，下面的窗口才能接住。
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        if !panelFrame.insetBy(dx: -12, dy: -12).contains(point) {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        window?.alphaValue = 1
        window?.ignoresMouseEvents = false
        surfaceDelegate?.surfaceDidEndDragging(dropped: operation != [])
    }
}
