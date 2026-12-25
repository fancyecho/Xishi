import AppKit
import ScrollCore

/// Tide：贴底的一块玻璃，卡片立在上面。选中的那张被浪托起，越过玻璃上沿，左右跟着起伏。
@MainActor
final class TideSurface: FlippedView, HistorySurface {
    static let heroScale: CGFloat = 1.06
    private static let trayHeight: CGFloat = 250, margin: CGFloat = 14, gap: CGFloat = 16, edge: CGFloat = 30
    /// 卡片静止时下沿离玻璃上沿多远。
    private static let base: CGFloat = 216

    weak var surfaceDelegate: SurfaceDelegate?
    let field = QueryField()
    let library: Library
    var leavesInPlace: Bool { true }

    private let liquid = NSGlassEffectContainerView(), basin = FlippedView(), tray = NSGlassEffectView(), tab = NSGlassEffectView(), over = FlippedView(), capsuleBody = FlippedView(), magnifier = NSImageView(), count = NSTextField(labelWithString: "")
    private let veil = CALayer(), pool = CALayer(), glow = CAGradientLayer(), stand = CALayer(), emptyLabel = CALayer()
    private var theme = TideTheme(isDark: false)

    private var passages: [[Clip]] = [], cards: [Int64: TideCard] = [:]
    /// 从左到右的每一列是哪几张：多数一张，挨着的短内容两张叠一列。
    private var columns: [[Int]] = [], columnOf: [Int] = [], strips: [Int64: Typeset?] = [:]
    /// 最新的一件排第几：前面的都是固定的“常用”，在最左边，打开时露不出来，往左一步就到。
    private var home = 0
    private let homeLine = CALayer()
    private static let porch: CGFloat = 48
    /// 上下移动后左右走，尽量留在同一排。
    private var lane = 0
    /// 静止时每列的左边和宽度；浪只在附近几列上叠加。
    private var starts: [CGFloat] = [], widths: [CGFloat] = [], dayLabels: [Int: String] = [:], dayLayers: [Int: CALayer] = [:], total: CGFloat = 0
    private var swell: [Spring] = []

    private(set) var selected = 0, inner = 0
    /// 最近一次是怎么操作的，决定起伏的脾气：方向键带一点浪，指针和滚动要稳。
    private enum Input { case keyboard, pointer, scroll }
    private var input = Input.keyboard
    /// 滚得快时水面放平，免得一路上每张都起落一遍。1 是平时，0 是全平。
    private var calm = Spring(1), speed: CGFloat = 0, lastWheel: CFTimeInterval = 0
    /// 搜索那块隆起的高度（0 到 1）和宽度。
    private var seek = Spring(0), seekWidth = Spring(200)
    private var offset = Spring(0), zoom = Spring(0), gone = Spring(1), isDragging = false
    /// 指针刚被方向键或滚动“冷落”时停在哪，动过几个点才重新算数。
    private var asleepAt: CGPoint? = .zero, pointer = CGPoint.zero
    private var pinching = false, leaving = false, taking = false, touched = false
    private var pieceScroll: CGFloat = 0, builtQuery = ""
    private var words = TimeWords(), scale: CGFloat = 2, isShown = false
    private lazy var ticker = Ticker { [weak self] in self?.tick($0) }
    private var lastTick: CFTimeInterval = 0, onLeft: (() -> Void)?, leaveDeadline: CFTimeInterval = 0
    private var pressed: CGPoint?
    private var fullTexts: [Int64: Typeset] = [:]
    /// 离屏出图时没有合成器，玻璃画不出来，用一块近似的底代替。
    var drawsFlatGlass = false { didSet { liquid.isHidden = drawsFlatGlass } }

    init(library: Library) {
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        for layer in [veil, pool, stand, emptyLabel] { layer.actions = TideCard.quiet }
        glow.actions = TideCard.quiet.merging(["colors": NSNull(), "locations": NSNull()]) { $1 }
        layer?.addSublayer(veil)
        veil.backgroundColor = Palette.color(0x050B14)
        veil.opacity = 0
        tray.cornerRadius = 30
        tray.style = .regular
        // 两块玻璃放进同一个容器，靠近时系统会把它们融成一体：打字时托盘顶边自己隆起一块，装搜索的字。
        tab.style = .regular
        tab.cornerRadius = 22
        liquid.spacing = 40
        liquid.contentView = basin
        basin.addSubview(tray)
        basin.addSubview(tab)
        addSubview(liquid)
        over.wantsLayer = true
        addSubview(over)
        pool.masksToBounds = true
        pool.cornerRadius = 30
        pool.cornerCurve = .continuous
        over.layer?.addSublayer(pool)
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        pool.addSublayer(glow)
        for layer in [stand, emptyLabel] { over.layer?.addSublayer(layer) }
        homeLine.actions = TideCard.quiet
        homeLine.isHidden = true
        stand.addSublayer(homeLine)

        magnifier.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        field.font = .systemFont(ofSize: 20, weight: .medium)
        count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        for view in [magnifier, field, count] { capsuleBody.addSubview(view) }
        addSubview(capsuleBody)
        capsuleBody.alphaValue = 0
        field.surface = self
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityRole(.list)
        setAccessibilityLabel("复制过的内容")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        theme = .current(for: effectiveAppearance)
        let ink = NSColor(cgColor: Palette.color(theme.ink))!, soft = NSColor(cgColor: Palette.color(theme.soft))!
        field.textColor = ink
        field.caretColor = ink
        magnifier.contentTintColor = soft
        count.textColor = soft
        pool.backgroundColor = drawsFlatGlass ? (theme.isDark ? Palette.color(0x1B2733, alpha: 0.86) : Palette.color(0xDCE5EA, alpha: 0.86)) : nil
        cards.values.forEach { $0.invalidate() }
        dayLayers.values.forEach { $0.removeFromSuperlayer() }
        dayLayers = [:]
        paint()
    }

    // MARK: - 数据到卡片

    func rebuild(arrived: Clip?) {
        let keep = selectedClip?.id, wasFirst = selected == home, old = (selected, inner), oldHome = home, sameQuery = library.query == builtQuery
        builtQuery = library.query
        words = TimeWords()
        // 搜索时不分区，都按时间排。
        let fixed = library.query.isEmpty ? library.pinned : []
        let recent = library.query.isEmpty ? Grouping.group(library.clips.filter { $0.pinnedAt == nil }) : library.clips.map { [$0] }
        let hadHome = isShown && columnOf.indices.contains(home) ? starts[columnOf[home]] : nil
        // 历史空了、只剩固定的时，就当普通的一排放。
        passages = recent.isEmpty ? fixed.map { [$0] } : fixed.reversed().map { [$0] } + recent
        home = recent.isEmpty ? 0 : fixed.count

        var breaks: Set<Int> = []
        for index in passages.indices.dropFirst() where index > home && words.days(from: passages[index - 1].last!.createdAt) != words.days(from: passages[index][0].createdAt) { breaks.insert(index) }
        // “常用”里先固定的离最新那件最近，叠着时也在上面。
        columns = Grouping.columns(passages.map(isShort), breaks: breaks.union([home])).map { $0[0] < home ? $0.reversed() : $0 }
        columnOf = Array(repeating: 0, count: passages.count)
        for (column, members) in columns.enumerated() { for index in members { columnOf[index] = column } }

        var alive: [Int64: TideCard] = [:]
        starts = []
        widths = []
        dayLabels = [:]
        var x = Self.edge
        for members in columns {
            if home > 0, members[0] == home {
                dayLabels[home] = "常用"
                x += Self.porch
            }
            if breaks.contains(members[0]) {
                dayLabels[members[0]] = words.day(passages[members[0]][0].createdAt)
                x += 40
            }
            let half = members.count > 1, made = members.map { card(for: passages[$0], isHalf: half) }, width = made.map(\.natural).max()!
            for (index, card) in zip(members, made) { card.width = width; alive[passages[index][0].id] = card }
            starts.append(x)
            widths.append(width)
            x += width + Self.gap
        }
        total = x - Self.gap + Self.edge
        for (id, card) in cards where alive[id] == nil { card.root.removeFromSuperlayer() }
        cards = alive
        dayLayers.values.forEach { $0.removeFromSuperlayer() }
        dayLayers = [:]

        let stays = touched && !(arrived != nil && wasFirst)
        var next = (home, 0)
        if stays, let keep, let index = passages.firstIndex(where: { $0.contains { $0.id == keep } }) {
            next = (index, passages[index].firstIndex { $0.id == keep } ?? 0)
        } else if stays, sameQuery, !passages.isEmpty {
            next = (min(old.0, passages.count - 1), 0)
            next.1 = min(old.1, passages[next.0].count - 1)
        }
        // 还是原来那张时，起伏不用重来。
        let height = swell.indices.contains(selected) ? swell[selected].value : 0
        swell = Array(repeating: Spring(0), count: passages.count)
        (selected, inner) = next
        if swell.indices.contains(selected) { swell[selected].value = isShown ? height : 1 }

        if isShown {
            // 左边的“常用”多了或少了，右边的历史原地不动；自己换了区的，跟着它过去看一眼落在哪。
            if let hadHome, passages.indices.contains(home), !(oldHome == 0 && home == 0) {
                let moved = starts[columnOf[home]] - hadHome
                offset.value += moved
                offset.target += moved
            }
            if sameQuery, keep != nil, keep == selectedClip?.id, (old.0 < oldHome) != (selected < home) { offset.target = centered(on: selected) }
            offset.target = min(max(offset.target, scrollRange.lowerBound), scrollRange.upperBound)
            // 先算出不动画时该在哪，再让每张从刚才的位置滑过去。
            let places = positions()
            for index in visible(places) { if let card = cards[passages[index][0].id], let last = card.lastX { card.drift.value = last - places.x[index]; card.drift.velocity = 0
                if let bottom = card.lastBottom { card.hop.value = bottom - restingBottom(of: index); card.hop.velocity = 0 }
            } }
        } else {
            settle()
            AppIcons.shared.prepare(library.clips)
        }
        paint()
        wake()
    }

    /// 半张卡片放得下的短内容。排一次就记住。
    private func isShort(_ clips: [Clip]) -> Bool {
        guard clips.count == 1 else { return false }
        if clips[0].kind == .color { return true }
        if let known = strips[clips[0].id] { return known != nil }
        if strips.count > 2_000 { strips = [:] }
        let strip = Typesetter.strip(clips[0])
        strips[clips[0].id] = .some(strip)
        return strip != nil
    }

    private func card(for clips: [Clip], isHalf: Bool) -> TideCard {
        let id = clips[0].id, old = cards[id]
        if let old, old.clips.count == clips.count, old.isPicture == clips[0].hasPicture, old.isHalf == isHalf { return old }
        old?.root.removeFromSuperlayer()
        let card = TideCard(clips: clips, library: library, isHalf: isHalf, strip: strips[id] ?? nil)
        card.fullText = fullText(for: clips[0], card: card)
        // 只是换了搭档的，从原来的地方滑过去；真正新来的才从下面浮上来。
        if let old { card.lastX = old.lastX; card.lastBottom = old.lastBottom } else if isShown { card.rise.value = 0; card.rise.target = 1 }
        return card
    }

    private func fullText(for clip: Clip, card: TideCard) -> Typeset? {
        guard let typeset = card.typeset, typeset.isTruncated else { return nil }
        if let hit = fullTexts[clip.id] { return hit }
        return Typesetter.piece(clip, fullText: clip.text, maxWidth: 820)
    }

    private func loadFullText() {
        guard let clip = selectedClip, clip.characterCount > clip.text.count, fullTexts[clip.id] == nil else { return }
        Task {
            guard let payloads = try? await library.store.payloads(for: clip.id), let text = PasteboardWriter.plainText(clip, payloads: payloads), let full = Typesetter.piece(clip, fullText: text, maxWidth: 820) else { return }
            if fullTexts.count > 12 { fullTexts = [:] }
            fullTexts[clip.id] = full
            cards[clip.id]?.fullText = full
            cards[clip.id]?.invalidate()
            paint()
        }
    }

    func pictureReady(_ id: Int64) {
        guard let index = passages.firstIndex(where: { $0.contains { $0.id == id } }), let card = cards[passages[index][0].id] else { return }
        card.invalidate()
        // 裁掉窗口截图的透明阴影后比例可能变了，这一张要重新量。
        if passages[index][0].id == id {
            let size = library.pointSize(of: passages[index][0]), wanted = TideCard.pictureWidth(size)
            if abs(wanted - card.natural) > 1.5 {
                card.root.removeFromSuperlayer()
                cards[passages[index][0].id] = nil
                rebuild(arrived: nil)
                return
            }
        }
        paint()
    }

    // MARK: - 选择

    var selectedClip: Clip? {
        guard passages.indices.contains(selected) else { return nil }
        return passages[selected][min(inner, passages[selected].count - 1)]
    }

    var stage: Stage { zoom.target > 0.5 ? .piece : .row }

    private func select(_ index: Int, inner newInner: Int = 0, by source: Input = .keyboard) {
        guard passages.indices.contains(index) else { return }
        touched = true
        if columns[columnOf[index]].count > 1 { lane = columns[columnOf[index]].firstIndex(of: index) ?? 0 }
        if index != selected || newInner != inner { pieceScroll = 0 }
        selected = index
        inner = min(max(newInner, 0), passages[index].count - 1)
        input = source
        if source == .keyboard {
            isDragging = false
            asleepAt = pointer
            offset.target = centered(on: index)
        }
        if index > passages.count - 40 { surfaceDelegate?.surfaceWantsMore() }
        if stage == .piece { loadFullText() }
        paint()
        wake()
        if isShown, source != .scroll, let clip = selectedClip { Spoken.announce(Spoken.words(for: clip, time: words)) }
    }

    func step(_ delta: Int) {
        guard !passages.isEmpty else { return }
        if passages[selected].indices.contains(inner + delta) { select(selected, inner: inner + delta); return }
        let next = columnOf[selected] + delta
        guard columns.indices.contains(next) else { return }
        // 从落单的走进叠着的一列时，回到刚才那一排。
        let index = columns[next][min(lane, columns[next].count - 1)]
        select(index, inner: delta > 0 ? 0 : passages[index].count - 1)
    }

    func stepLine(_ delta: Int) {
        guard passages.indices.contains(selected) else { return }
        if stage == .piece, (cards[passages[selected][0].id]?.overflow(limit: limit) ?? 0) > 0 { scrollPiece(by: CGFloat(delta) * 120) } else if passages[selected].indices.contains(inner + delta) { select(selected, inner: inner + delta) } else {
            let members = columns[columnOf[selected]]
            if let place = members.firstIndex(of: selected), members.indices.contains(place + delta) { select(members[place + delta]) }
        }
    }

    /// 往左到头先停在最新的一件，再按一次才到“常用”的尽头。
    func selectEdge(last: Bool) { if !passages.isEmpty { select(last ? passages.count - 1 : selected == home ? 0 : home) } }

    func visibleClip(number: Int) -> Clip? {
        let places = positions(), low = tray.frame.minX - 2, high = tray.frame.maxX + 2
        let shown = visible(places).filter { places.x[$0] >= low && places.x[$0] + places.width[$0] <= high }
        guard shown.indices.contains(number - 1) else { return nil }
        select(shown[number - 1])
        return selectedClip
    }

    func go(to stage: Stage) {
        zoom.target = stage == .piece && !passages.isEmpty ? 1 : 0
        pieceScroll = 0
        if stage == .piece { loadFullText() }
        if reduceMotion { zoom.snap(to: zoom.target) }
        paint()
        wake()
    }

    func zoomBy(_ delta: Int) { go(to: delta > 0 ? .piece : .row) }

    func space() {
        guard let clip = selectedClip, let card = cards[passages[selected][0].id] else { return }
        if stage != .piece, clip.isScreenshot, clip.screenRect != nil, let picture = library.picture(for: clip, level: 1), let window {
            surfaceDelegate?.surface(returnToPlace: clip, picture: picture.image, from: window.convertToScreen(convert(card.frame, to: nil)))
        } else {
            go(to: stage == .piece ? .row : .piece)
        }
    }

    func take(plainText: Bool) { if let clip = selectedClip { surfaceDelegate?.surface(take: clip, plainText: plainText) } }
    func pinSelected() {
        guard let clip = selectedClip else { return }
        // 选中的要跟着它走，不能当成“还没动过”又回到最新一件。
        touched = true
        input = .keyboard
        asleepAt = pointer
        surfaceDelegate?.surface(togglePin: clip)
    }
    func deleteSelected() { if let clip = selectedClip { surfaceDelegate?.surface(delete: clip) } }
    func hidePill() {}

    // MARK: - 水面

    private struct Positions { var x: [CGFloat], width: [CGFloat] }

    /// 所有卡片这一刻在屏幕上的左边和宽度。
    ///
    /// 静止时的位置是唯一的依据：浮起的那张以自己的中线为准向两边长，把别人对称地推开。
    /// 指针落在哪张也按静止位置判断，所以浮起不会反过来改变判断，不会来回追。
    private func positions() -> Positions {
        let count = columns.count
        var centers = [CGFloat](repeating: 0, count: count), grown = widths, push = [CGFloat](repeating: 0, count: count)
        var right: CGFloat = 0
        let shift = tray.frame.minX - offset.value
        for c in 0..<count {
            let s = columns[c].map { swell[$0].value }.max() ?? 0
            guard abs(s) > 0.0005 else { continue }
            grown[c] = widths[c] * (1 + (Self.heroScale - 1) * s)
            push[c] = (grown[c] - widths[c]) / 2 + 3 * max(0, s)
            right += push[c]
        }
        var left: CGFloat = 0
        for c in 0..<count {
            right -= push[c]
            centers[c] = starts[c] + widths[c] / 2 + shift + left - right
            left += push[c]
        }
        // 停在两头时没有地方可推，整排往里让，头尾那张不会被挤出玻璃。
        if count > 0 {
            let head = starts[0] + shift, tail = starts[count - 1] + widths[count - 1] + shift, low = tray.frame.minX + 16, high = tray.frame.maxX - 16
            let into = max(0, min(head, max(low, head - 200)) - centers[0] + grown[0] / 2) * (head > low - 1 ? 1 : 0), back = max(0, centers[count - 1] + grown[count - 1] / 2 - tail) * (tail < high + 1 ? 1 : 0)
            let edge = into > 0 && back > 0 ? (into - back) / 2 : into - back
            if edge != 0 { for c in 0..<count { centers[c] += edge } }
        }
        let width = passages.indices.map { widths[columnOf[$0]] * (1 + (Self.heroScale - 1) * swell[$0].value) }
        return Positions(x: passages.indices.map { centers[columnOf[$0]] - width[$0] / 2 }, width: width)
    }

    private func isUpper(_ index: Int) -> Bool { let members = columns[columnOf[index]]; return members.count > 1 && members[0] == index }

    /// 静止时下沿在哪：叠着的上面那张，让出下面一张的高度。
    private func restingBottom(of index: Int) -> CGFloat { tray.frame.minY + Self.base - (isUpper(index) ? TideCard.half + TideCard.split : 0) }

    /// 离选中的隔了几列。同一列的另一张不跟着动。
    private func distance(_ index: Int) -> Int { index == selected ? 0 : columnOf[index] == columnOf[selected] ? .max : abs(columnOf[index] - columnOf[selected]) }

    private func visible(_ p: Positions) -> [Int] {
        let low = tray.frame.minX - 40, high = tray.frame.maxX + 40
        return passages.indices.filter { p.x[$0] + p.width[$0] > low && p.x[$0] < high }
    }

    private var scrollRange: ClosedRange<CGFloat> {
        let spare = total - tray.frame.width
        // 东西少就居中，不靠在左边留一大片空。
        return spare > 0 ? 0...spare : spare / 2...spare / 2
    }

    /// 打开时滚到这里：最新的一件在左边，再往左只露出“常用”的字。
    private var homeOffset: CGFloat {
        guard home > 0, columnOf.indices.contains(home) else { return scrollRange.lowerBound }
        return min(max(starts[columnOf[home]] - Self.porch - 20, scrollRange.lowerBound), scrollRange.upperBound)
    }

    /// 这一点是不是在“常用”两个字那一带。
    private func isPorch(_ point: CGPoint) -> Bool {
        guard home > 0, columnOf.indices.contains(home), tray.frame.contains(point) else { return false }
        let x = point.x - tray.frame.minX + offset.value, edge = starts[columnOf[home]]
        return x > edge - Self.porch - Self.gap + 6 && x < edge - 8
    }

    private func centered(on index: Int) -> CGFloat {
        guard passages.indices.contains(index) else { return scrollRange.lowerBound }
        let column = columnOf[index]
        // 看历史时左边最多露出“常用”两个字。
        if home > 0, index >= home { return min(max(starts[column] + widths[column] / 2 - tray.frame.width / 2, homeOffset), scrollRange.upperBound) }
        return min(max(starts[column] + widths[column] / 2 - tray.frame.width / 2, scrollRange.lowerBound), scrollRange.upperBound)
    }

    /// 按静止位置，这一点落在哪张。换到隔壁要多走几个点，免得停在缝上来回跳。
    private func resting(at place: CGPoint) -> Int? {
        guard !columns.isEmpty, !isPorch(place) else { return nil }
        let point = place.x - tray.frame.minX + offset.value, half = Self.gap / 2
        var column = 0
        if passages.indices.contains(selected), case let home = columnOf[selected], point > starts[home] - half - 5, point < starts[home] + widths[home] + half + 5 { column = home } else {
            var low = 0, high = columns.count - 1
            while low < high { let middle = (low + high) / 2; if point > starts[middle] + widths[middle] + half { low = middle + 1 } else { high = middle } }
            column = low
        }
        let members = columns[column]
        guard members.count > 1 else { return members[0] }
        // 上下两张也一样，要越过中缝几个点才换。
        let seam = tray.frame.minY + Self.base - TideCard.half - TideCard.split / 2, slack: CGFloat = selected == members[0] ? 4 : selected == members[1] ? -4 : 0
        return place.y > seam + slack ? members[1] : members[0]
    }

    /// 推进一帧，返回还有没有在动的。
    @discardableResult
    func advance(_ dt: CGFloat) -> Bool {
        var busy = false
        // 停手后速度自己衰减，水面随之隆起。
        if speed > 1 { speed *= pow(0.0006, dt); busy = true } else { speed = 0 }
        let rush = min(max((speed - 260) / 900, 0), 1)
        calm.target = input == .scroll ? 1 - rush * rush * (3 - 2 * rush) : 1
        calm.advance(dt, response: 0.16)
        let wavy = input == .keyboard
        for i in passages.indices {
            let distance = distance(i)
            swell[i].target = distance == 0 ? calm.value : distance == 1 ? 0.13 * calm.value : distance == 2 && wavy ? 0.04 : 0
            if swell[i].isSettled { continue }
            busy = true
            // 方向键是一下一下的，带一点浪才有劲；指针和滚动是连着的，一丝回弹都会显得晃。
            swell[i].advance(dt, response: wavy ? 0.28 + 0.03 * CGFloat(min(distance, 3)) : 0.24, damping: wavy ? 0.84 : 1)
        }
        if !isDragging {
            offset.advance(dt, response: input == .keyboard ? 0.34 : 0.24)
            if input == .scroll, !offset.isSettled { followPointer() }
        }
        if !pinching { zoom.advance(dt, response: 0.34, damping: 0.9) }
        gone.advance(dt, response: leaving ? 0.2 : 0.3, damping: leaving ? 1 : 0.9)
        seek.advance(dt, response: 0.26, damping: 0.92)
        seekWidth.advance(dt, response: 0.2)
        for card in cards.values {
            card.drift.advance(dt, response: 0.32, damping: 0.95)
            card.hop.advance(dt, response: 0.32, damping: 0.95)
            card.rise.advance(dt, response: 0.32, damping: 0.84)
            busy = busy || !card.drift.isSettled || !card.hop.isSettled || !card.rise.isSettled
        }
        return busy || pinching || isDragging || !(calm.isSettled && offset.isSettled && zoom.isSettled && gone.isSettled && seek.isSettled && seekWidth.isSettled)
    }

    private func settle() {
        speed = 0
        calm.snap(to: 1)
        for i in passages.indices { let distance = distance(i); swell[i].snap(to: distance == 0 ? 1 : distance == 1 ? 0.13 : 0) }
        if offset.target < scrollRange.lowerBound || offset.target > scrollRange.upperBound || !touched { offset.target = centered(on: selected) }
        offset.snap(to: offset.target)
        for card in cards.values { card.drift.snap(to: 0); card.hop.snap(to: 0); card.rise.snap(to: 1) }
        seek.snap(to: seek.target)
        seekWidth.snap(to: seekWidth.target)
    }

    private func wake() {
        guard isShown else { return }
        if reduceMotion, !isDragging, !leaving { settle(); zoom.snap(to: zoom.target); gone.snap(to: gone.target); paint(); return }
        guard !ticker.isRunning else { return }
        lastTick = 0
        ticker.start(on: self)
    }

    private func tick(_ now: CFTimeInterval) {
        let dt = lastTick == 0 ? 1.0 / 60 : min(now - lastTick, 1.0 / 20)
        lastTick = now
        let busy = advance(CGFloat(dt))
        paint()
        if leaving, CACurrentMediaTime() >= leaveDeadline { finishLeaving(); return }
        if !busy, !behind { stopTicking() }
    }

    private func stopTicking() { ticker.stop() }

    /// 按住 ⌘ 时，前九张标上数字，直接按就拿走。
    var showsNumbers = false { didSet { if showsNumbers != oldValue { paint() } } }

    // MARK: - 每一帧

    private var limit: CGSize { CGSize(width: min(1_080, bounds.width - 160), height: min(600, tray.frame.minY - (seek.target > 0 ? 130 : 90))) }
    private var behind = false

    func paint() {
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let slide = gone.value * (Self.trayHeight + 60)
        liquid.frame = bounds
        basin.frame = bounds
        tray.frame = CGRect(x: Self.margin, y: bounds.height - Self.margin - Self.trayHeight + slide, width: bounds.width - 2 * Self.margin, height: Self.trayHeight)
        over.frame = bounds
        veil.frame = bounds
        veil.opacity = Float(min(max(zoom.value, 0), 1) * 0.42 * (1 - min(max(gone.value, 0), 1)))
        pool.frame = tray.frame

        let p = positions(), shown = visible(p), z = min(max(zoom.value, 0), 1.06)
        var numbered: [Int: Int] = [:]
        if showsNumbers { for (order, index) in shown.filter({ p.x[$0] >= tray.frame.minX - 2 && p.x[$0] + p.width[$0] <= tray.frame.maxX + 2 }).prefix(9).enumerated() { numbered[index] = order + 1 } }
        var alive: Set<Int64> = [], budget = isShown ? 3 : Int.max
        behind = false
        for index in shown.sorted(by: { abs($0 - selected) < abs($1 - selected) }) {
            let id = passages[index][0].id
            guard let card = cards[id] else { continue }
            alive.insert(id)
            let isHero = index == selected, lift = swell[index].value
            // 清晰的大图只给浪峰附近的几张；一帧最多补三张，免得卡。
            var look = TideCard.Look(inner: isHero ? inner : 0, query: library.query, isDark: theme.isDark, isSharp: lift > 0.08, level: isHero && zoom.target > 0.5 ? 1 : 0, scale: scale)
            if let worn = card.worn, worn != look, worn.inner == look.inner, worn.query == look.query, worn.isDark == look.isDark {
                if !look.isSharp, worn.isSharp { look = worn } else if budget > 0 { budget -= 1 } else { look = worn; behind = true }
            }
            card.dress(look, theme: theme, library: library)
            if card.root.superlayer == nil { stand.addSublayer(card.root) }
            card.root.isHidden = false

            let rise: CGFloat = card.rise.value, k: CGFloat = 1 + (Self.heroScale - 1) * lift, up: CGFloat = min(max(lift, 0), 1)
            var center: CGFloat = p.x[index] + p.width[index] / 2 + card.drift.value
            // 叠在下面的那张少抬一点，不顶到上面。
            let rest = restingBottom(of: index)
            var bottom: CGFloat = rest + card.hop.value - (card.isHalf && !isUpper(index) ? 4 : 9) * lift + (1 - rise) * 70
            var size = CGSize(width: card.width * k, height: card.tall * k), opacity: CGFloat = min(1, rise * 1.6)
            if isHero, z > 0 {
                let big = card.pieceSize(limit: limit), middle: CGFloat = (tray.frame.minY - slide + 14) / 2
                center = mix(center, bounds.width / 2, z)
                bottom = mix(bottom, middle + big.height / 2 + slide * 0.2, z)
                size = CGSize(width: mix(size.width, big.width, z), height: mix(size.height, big.height, z))
            }
            if isHero, taking {
                // 被拿走的那件往上走，变小，散掉；其余随玻璃一起落下去。
                let g: CGFloat = min(max(gone.value, 0), 1), shrink: CGFloat = 1 - 0.3 * g
                bottom -= slide * (1 - z) + g * 130
                size = CGSize(width: size.width * shrink, height: size.height * shrink)
                opacity = 1 - g
            }
            // 靠近玻璃两端时淡出，不冲到外面。
            var cutLeft: CGFloat?, cutRight: CGFloat?
            if !isHero || z == 0 {
                let left: CGFloat = tray.frame.minX + 8 - (center - size.width / 2), right: CGFloat = tray.frame.maxX - 8 - (center - size.width / 2)
                if left > 0 { cutLeft = left } else if right < size.width { cutRight = right }
            }
            card.lastX = p.x[index]
            card.lastBottom = rest
            card.root.opacity = Float(opacity)
            card.root.zPosition = isHero && z > 0 ? 200 : lift * 100
            // 压暗只看自己浮起多少，不看离选中的有几张，指针一动整排才不会跟着闪。
            let dark: CGFloat = (1 - up) * theme.shade + (isHero ? 0 : 0.3 * min(z, 1))
            if isHero { card.label(details(passages[index][min(inner, passages[index].count - 1)]), theme: theme, scale: scale) }
            card.place(center: center, bottom: bottom, size: size, lift: up, zoom: isHero ? min(z, 1) : 0, shade: dark, limit: limit, offset: isHero ? pieceScroll : 0, theme: theme)
            card.number(showsNumbers ? numbered[index] : nil, theme: theme, scale: scale)
            card.shine(at: input == .pointer && isHero ? CGPoint(x: pointer.x - card.frame.minX, y: pointer.y - card.frame.minY) : nil, strength: up)
            card.cut(left: cutLeft, right: cutRight)
        }
        for (id, card) in cards where !alive.contains(id) { card.root.isHidden = true; card.lastX = nil; card.lastBottom = nil }
        paintDays(p, shown: Set(shown))
        paintWater(p)
        paintCapsule()
        paintEmpty()
    }

    /// 隔夜的地方竖写日期。
    private func paintDays(_ p: Positions, shown: Set<Int>) {
        for (index, layer) in dayLayers { layer.isHidden = !shown.contains(index) }
        for (index, label) in dayLabels where shown.contains(index) {
            let layer = dayLayers[index] ?? {
                let layer = CALayer()
                layer.actions = TideCard.quiet
                if let (image, size) = VerticalText.image(label, color: Palette.color(theme.soft), scale: scale) { layer.contents = image; layer.bounds = CGRect(origin: .zero, size: size) }
                stand.addSublayer(layer)
                dayLayers[index] = layer
                return layer
            }()
            // “常用”说的是它左边那一片，挨着左边放，后面跟一道细线。
            let isHome = index == home && home > 0
            let x = isHome ? tray.frame.minX - offset.value + starts[columnOf[index]] - 40 : p.x[index] - 28 - 6 * max(0, swell[index].value) + (cards[passages[index][0].id]?.drift.value ?? 0)
            layer.position = CGPoint(x: x, y: tray.frame.minY + Self.base - TideCard.height / 2)
            layer.opacity = x < tray.frame.minX + 24 || x > tray.frame.maxX - 24 ? 0 : 1
            if isHome {
                homeLine.backgroundColor = Palette.color(theme.soft, alpha: 0.35)
                homeLine.frame = CGRect(x: x + 19, y: layer.position.y - 44, width: 1, height: 88)
                homeLine.opacity = layer.opacity
            }
        }
        homeLine.isHidden = home == 0 || !shown.contains(home)
    }

    /// 玻璃上映出浮起那张的颜色。位置取自各张浮起的程度，从一张换到另一张时，光会在它们之间流过去。
    private func paintWater(_ p: Positions) {
        var weight: CGFloat = 0, center: CGFloat = 0, width: CGFloat = 0, peak: CGFloat = 0
        for i in passages.indices {
            let s = max(0, swell[i].value - 0.14)
            guard s > 0 else { continue }
            weight += s
            center += s * (p.x[i] + p.width[i] / 2)
            width += s * p.width[i]
            peak = max(peak, s / 0.86)
        }
        guard weight > 0.001, passages.indices.contains(selected), let card = cards[passages[selected][0].id] else {
            glow.isHidden = true
            return
        }
        center /= weight
        width /= weight
        glow.isHidden = false
        let color = card.light(theme), reach = max(width * 1.7, 420)
        glow.colors = [color.copy(alpha: 1)!, color.copy(alpha: 0.42)!, color.copy(alpha: 0)!]
        glow.locations = [0, 0.42, 1]
        glow.frame = CGRect(x: center - tray.frame.minX - reach, y: 40, width: reach * 2, height: 290)
        glow.opacity = theme.glow * Float(min(peak, 1))
    }

    private func details(_ clip: Clip) -> String {
        if !library.query.isEmpty, let line = clip.recognizedText?.split(separator: "\n").first(where: { line in library.query.lowercased().split(separator: " ").contains { line.lowercased().contains($0) } }) {
            return "图中有“\(line.count > 16 ? line.prefix(15) + "…" : line)”"
        }
        var parts = [words.short(clip.createdAt)]
        if clip.pinnedAt != nil, !library.query.isEmpty { parts.insert("常用", at: 0) }
        if clip.kind == .file, clip.hasPicture, let name = clip.text.split(separator: "\n").first { parts.insert(name.count > 26 ? name.prefix(14) + "…" + name.suffix(11) : String(name), at: 0) }
        switch clip.kind {
        case .image: if let size = clip.pixelSize { parts.append("\(Int(size.width)) × \(Int(size.height))") }
        case .code, .json: parts.append("\(clip.text.split(separator: "\n", omittingEmptySubsequences: false).count) 行")
        case .file where clip.characterCount > 1: parts.append("\(clip.characterCount) 个文件")
        case .text where clip.characterCount > 12: parts.append("\(clip.characterCount.formatted()) 字")
        default: break
        }
        let siblings = passages[selected].count
        if siblings > 1 { parts.append("\(siblings) 张里的第 \(inner + 1) 张") }
        return parts.joined(separator: "   ")
    }

    // MARK: 搜索

    func queryChanged(_ text: String, composing: Bool) {
        if !composing { library.search(text) }
        zoom.target = 0
        paint()
        wake()
    }

    func clearQuery() {
        field.stringValue = ""
        field.currentEditor()?.string = ""
        setCount("")
    }

    func setCount(_ text: String) {
        count.stringValue = text
        count.sizeToFit()
        paintCapsule()
    }

    /// 打字时托盘顶边隆起一块，字就写在上面。
    private func paintCapsule() {
        let text = field.shownText, shown = !text.isEmpty || field.isComposing
        let typed = ceil((text as NSString).size(withAttributes: [.font: field.font!]).width), wanted = min(max(typed + 74 + count.frame.width + 30, 220), 620)
        seek.target = shown ? 1 : 0
        if shown { seekWidth.target = wanted }
        if !isShown || reduceMotion || seek.value < 0.01 { seekWidth.snap(to: seekWidth.target) }
        if !isShown || reduceMotion { seek.snap(to: seek.target) }
        let open = min(max(seek.value, 0), 1.05), rise: CGFloat = 46, width = seekWidth.value, left = (bounds.width - width) / 2
        // 收起时整块沉在托盘里面，看不出来。
        tab.frame = CGRect(x: left, y: tray.frame.minY + 40 - (rise + 40) * open, width: width, height: rise + 44)
        tab.isHidden = open < 0.01
        // 透明但不隐藏，藏起来就收不到第一个字。
        capsuleBody.alphaValue = min(max(open * 2 - 1, 0), 1) * (1 - min(max(gone.value, 0), 1))
        capsuleBody.frame = CGRect(x: left, y: tray.frame.minY - rise * open, width: width, height: rise)
        magnifier.frame = CGRect(x: 18, y: 14, width: 20, height: 20)
        field.frame = CGRect(x: 44, y: 11, width: max(max(width, wanted) - 44 - count.frame.width - 26, 80), height: 27)
        count.setFrameOrigin(CGPoint(x: width - count.frame.width - 20, y: 16))
    }

    private var emptyKey = ""
    private func paintEmpty() {
        emptyLabel.isHidden = !passages.isEmpty
        guard passages.isEmpty else { return }
        let (title, hint) = library.query.isEmpty ? ("复制点什么，它会出现在这里", "截图也会自己进来。东西多了，直接打字就能找。") : ("没有找到“\(library.query)”", "按 Esc 回到全部"), key = title + "\(theme.isDark)"
        if key != emptyKey, let (top, a) = SmallText.image(title, size: 19, weight: .medium, color: Palette.color(theme.ink), scale: scale), let (below, b) = SmallText.image(hint, size: 13.5, color: Palette.color(theme.soft), scale: scale) {
            emptyLabel.sublayers?.forEach { $0.removeFromSuperlayer() }
            emptyLabel.bounds = CGRect(x: 0, y: 0, width: max(a.width, b.width), height: a.height + 8 + b.height)
            for (image, size, y) in [(top, a, CGFloat(0)), (below, b, a.height + 8)] {
                let line = CALayer()
                line.contents = image
                line.frame = CGRect(x: (emptyLabel.bounds.width - size.width) / 2, y: y, width: size.width, height: size.height)
                emptyLabel.addSublayer(line)
            }
            emptyKey = key
        }
        emptyLabel.position = CGPoint(x: tray.frame.midX, y: tray.frame.midY)
    }

    // MARK: - 开合

    func prepare(size: CGSize, scale: CGFloat) {
        self.scale = scale
        frame = CGRect(origin: .zero, size: size)
        theme = .current(for: effectiveAppearance)
        leaving = false
        taking = false
        pinching = false
        touched = false
        isDragging = false
        showsNumbers = false
        speed = 0
        calm.snap(to: 1)
        input = .keyboard
        pointer = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? .zero
        // 打开时指针恰好停在上面不算数，动了才算。
        asleepAt = pointer
        selected = 0
        inner = 0
        lane = 0
        pieceScroll = 0
        zoom.snap(to: 0)
        gone.snap(to: 0)
        clearQuery()
        applyTheme()
        rebuild(arrived: nil)
        let first = visible(positions()).flatMap { passages[$0] }
        Task { await library.preload(first) }
    }

    func appear() {
        isShown = true
        guard !reduceMotion else { paint(); return }
        // 玻璃只差一点到位，第一帧就看得清内容；卡片从左到右一张张浮上来。
        gone.value = 0.2
        gone.target = 0
        for (order, index) in visible(positions()).enumerated() {
            guard let card = cards[passages[index][0].id] else { continue }
            card.rise.value = max(0.72 - CGFloat(order) * 0.13, 0.1)
            card.rise.target = 1
        }
        if swell.indices.contains(selected) { swell[selected].value = 0.25 }
        paint()
        wake()
    }

    func leave(taking: Bool, completion: @escaping () -> Void) {
        guard !reduceMotion else { completion(); return }
        leaving = true
        self.taking = taking
        onLeft = completion
        gone.target = 1
        leaveDeadline = CACurrentMediaTime() + (taking ? 0.2 : 0.16)
        wake()
    }

    private func finishLeaving() {
        let done = onLeft
        onLeft = nil
        done?()
    }

    func disappear() {
        isShown = false
        stopTicking()
        leaving = false
        taking = false
        onLeft = nil
        if !library.query.isEmpty { library.search("") }
    }

    // MARK: - 指针

    func covers(_ point: CGPoint) -> Bool { hits(convert(point, from: nil)) }

    private func hits(_ point: CGPoint) -> Bool {
        if tray.frame.contains(point) || (capsuleBody.alphaValue > 0.5 && capsuleBody.frame.contains(point)) { return true }
        return passages.indices.contains(selected) && cards[passages[selected][0].id]?.frame.contains(point) == true
    }

    /// 点到的是哪张。浮起的那张按它看得见的样子算，其余按静止位置算。
    private func index(at point: CGPoint) -> Int? {
        guard passages.indices.contains(selected) else { return nil }
        if cards[passages[selected][0].id]?.frame.contains(point) == true { return selected }
        guard stage == .row, tray.frame.contains(point) else { return nil }
        return resting(at: point)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { hits(convert(point, from: superview)) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 指到哪张，哪张浮起。
    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        if let still = asleepAt {
            guard hypot(pointer.x - still.x, pointer.y - still.y) > 3 else { return }
            asleepAt = nil
        }
        guard stage == .row, !leaving, !passages.isEmpty else { return }
        // 在玻璃上按静止位置找；移到浮起那张高出玻璃的部分时，保持不变。
        if tray.frame.contains(pointer), let index = resting(at: pointer), index != selected {
            select(index, by: .pointer)
        } else if input != .pointer, hits(pointer) {
            input = .pointer
        }
        paint()
        wake()
    }

    override func mouseExited(with event: NSEvent) { input = .keyboard; paint() }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // 点“常用”两个字：过去；已经在那边，就回来。
        if stage == .row, isPorch(point) { select(selected < home ? home : home - 1); return }
        guard let index = index(at: point) else { if stage == .piece { go(to: .row) }; return }
        pressed = point
        if index != selected { select(index, by: .pointer) }
        if let clip = selectedClip { library.prepareFullText(of: clip) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        // 指到时已经浮起、看清了，按一下就是要它。
        if pressed != nil { take(plainText: event.modifierFlags.contains(.shift)) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, let clip = selectedClip, let card = cards[passages[selected][0].id] else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - pressed.x, point.y - pressed.y) > 4, let items = surfaceDelegate?.surface(dragItemsFor: clip), !items.isEmpty else { return }
        self.pressed = nil
        let k = min(1, 240 / max(card.frame.width, card.frame.height)), body = card.frame
        for item in items { item.setDraggingFrame(CGRect(x: point.x - (point.x - body.minX) * k, y: point.y - (point.y - body.minY) * k, width: body.width * k, height: body.height * k), contents: card.snapshot(theme: theme)) }
        beginDraggingSession(with: items, event: event, source: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = index(at: convert(event.locationInWindow, from: nil)) else { return nil }
        select(index, inner: index == selected ? inner : 0, by: .pointer)
        return selectedClip.map { ClipMenu.make(for: $0, on: self) }
    }

    // MARK: - 触控板

    /// 就是滚动：一比一跟手，惯性由系统给，不吸附。
    /// 滑得快时水面放平，慢下来时指针底下的那张自己浮起来。
    override func scrollWheel(with event: NSEvent) {
        guard !passages.isEmpty, !leaving else { return }
        if event.modifierFlags.contains(.control) || (pinching && event.phase != []) {
            guard event.phase != .mayBegin, event.momentumPhase == [] else { return }
            pinch(event.scrollingDeltaY * 0.012, ended: event.phase == .ended || event.phase == .cancelled || event.phase == [])
            return
        }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY, precise = event.hasPreciseScrollingDeltas
        if stage == .piece {
            if abs(dy) >= abs(dx) { scrollPiece(by: -dy * (precise ? 1 : 34)) }
            return
        }
        touched = true
        input = .scroll
        pointer = convert(event.locationInWindow, from: nil)
        let delta = -(abs(dx) > abs(dy) ? dx : dy), range = scrollRange

        if !precise {
            // 普通滚轮是一格一格的，每格走一段，用弹簧接起来。
            offset.target = min(max(offset.target + delta * 46, range.lowerBound), range.upperBound)
        } else {
            let now = event.timestamp, dt = min(max(now - lastWheel, 1.0 / 240), 0.05), outside = offset.value < range.lowerBound || offset.value > range.upperBound
            lastWheel = now
            speed = speed * 0.6 + abs(delta) / dt * 0.4
            switch (event.phase, event.momentumPhase) {
            case (.began, _), (.changed, _), (.mayBegin, _):
                isDragging = true
                // 拉过头越来越沉。
                offset.snap(to: offset.value + (outside ? delta * 0.32 : delta))
            case (_, .began), (_, .changed):
                if outside {
                    // 惯性撞到头就松手，弹回来，不接着冲。
                    isDragging = false
                    offset.target = min(max(offset.value, range.lowerBound), range.upperBound)
                } else {
                    isDragging = true
                    offset.snap(to: offset.value + delta)
                }
            default:
                // 手指抬起或惯性结束：停在哪就是哪。
                isDragging = false
                offset.target = min(max(offset.value, range.lowerBound), range.upperBound)
                if event.phase == .ended || event.phase == .cancelled { speed *= 0.5 }
            }
        }
        followPointer()
        paint()
        wake()
    }

    /// 滚动时内容从指针下面经过，指针底下是哪张就是哪张。
    private func followPointer() {
        guard let index = resting(at: CGPoint(x: min(max(pointer.x, tray.frame.minX + 1), tray.frame.maxX - 1), y: pointer.y)), index != selected else { return }
        select(index, by: .scroll)
    }

    private func scrollPiece(by delta: CGFloat) {
        guard passages.indices.contains(selected), let card = cards[passages[selected][0].id] else { return }
        pieceScroll = min(max(pieceScroll + delta, 0), card.overflow(limit: limit))
        paint()
    }

    override func magnify(with event: NSEvent) { pinch(event.magnification * 1.3, ended: event.phase == .ended || event.phase == .cancelled) }

    private func pinch(_ delta: CGFloat, ended: Bool) {
        guard !passages.isEmpty else { return }
        if !pinching, delta > 0, stage == .row, let index = index(at: pointer) { select(index, by: .pointer) }
        touched = true
        pinching = !ended
        zoom.value = min(max(zoom.value + delta, 0), 1.06)
        zoom.velocity = 0
        zoom.target = zoom.value + (delta > 0 ? 0.2 : delta < 0 ? -0.2 : 0) > 0.5 ? 1 : 0
        if zoom.value > 0.3 { loadFullText() }
        paint()
        wake()
    }

    // MARK: - 旁白

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityChildren() -> [Any]? {
        guard let window else { return [field] }
        let shown = visible(positions()).compactMap { index -> Any? in
            guard let card = cards[passages[index][0].id] else { return nil }
            let clip = passages[index][index == selected ? inner : 0]
            let element = NSAccessibilityElement.element(withRole: .staticText, frame: window.convertToScreen(convert(card.frame, to: nil)), label: Spoken.words(for: clip, time: words), parent: self) as! NSAccessibilityElement
            element.setAccessibilitySelected(index == selected)
            return element
        }
        return shown + [field]
    }

    // MARK: - 测试用

    var isAtRest: Bool { !pinching && !isDragging && zoom.isSettled && offset.isSettled }
    var passageCount: Int { passages.count }
    func firstClip(at index: Int) -> Clip { passages[index][0] }
    func pick(_ index: Int) { select(index) }
    var trayFrame: CGRect { tray.frame }
    func restingPoint(of index: Int) -> CGPoint {
        let column = columnOf[index], tall = columns[column].count > 1 ? TideCard.half : TideCard.height
        return CGPoint(x: tray.frame.minX - offset.value + starts[column] + widths[column] / 2, y: restingBottom(of: index) - tall / 2)
    }
    func column(of index: Int) -> Int { columnOf[index] }
    var homeIndex: Int { home }
    var porchPoint: CGPoint { CGPoint(x: tray.frame.minX - offset.value + starts[columnOf[home]] - 40, y: tray.frame.midY) }
    /// 叠着的那几列，每列上下两张各是第几件。
    var pairs: [[Int]] { columns.filter { $0.count > 1 } }
    func shownFrame(of index: Int) -> CGRect { cards[passages[index][0].id]?.frame ?? .zero }
    var scrollOffset: CGFloat { offset.value }
    func finishMotion() { settle(); zoom.snap(to: zoom.target); gone.snap(to: 0); for _ in 0..<4 { paint() } }
}

extension TideSurface: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard let window, window.alphaValue > 0, !hits(convert(window.convertPoint(fromScreen: screenPoint), from: nil)) else { return }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        window?.alphaValue = 1
        window?.ignoresMouseEvents = false
        surfaceDelegate?.surfaceDidEndDragging(dropped: operation != [])
    }
}
