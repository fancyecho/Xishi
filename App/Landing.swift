import AppKit
import ScrollCore

/// 截图落下：从截的地方缩到屏幕底边，停一小会儿，再沉下去。
///
/// 用两个窗口。飞的时候铺满整屏但不接鼠标，不会挡住任何点击；停下后换成只有卡片大小的一个，能点开、能拖走。
@MainActor
final class Landing {
    /// 在后台准备好的图：裁掉窗口截图四周的透明阴影，范围也跟着收。
    struct Picture: @unchecked Sendable {
        var url: URL
        var image: CGImage
        var rect: CGRect?

        nonisolated init?(url: URL, rect: CGRect?) {
            guard let whole = ImageFile.thumbnail(of: url, longEdge: 1_400) else { return nil }
            self.url = url
            image = whole
            self.rect = rect
            let part = ImageFile.opaqueBounds(of: whole), width = CGFloat(whole.width), height = CGFloat(whole.height)
            guard part.width < 0.999 || part.height < 0.999,
                  let cropped = whole.cropping(to: CGRect(x: part.minX * width, y: part.minY * height, width: part.width * width, height: part.height * height).integral) else { return }
            image = cropped
            self.rect = rect.map { CGRect(x: $0.minX + part.minX * $0.width, y: $0.minY + part.minY * $0.height, width: part.width * $0.width, height: part.height * $0.height) }
        }
    }

    static let roomiest = CGSize(width: 208, height: 124), smallest = CGSize(width: 76, height: 48)
    private static let gap: CGFloat = 20, margin: CGFloat = 36, stay: TimeInterval = 1.7

    var onOpen: (() -> Void)?
    private let air = Landing.panel(), rest = Landing.panel()
    /// 外层带阴影，里层按圆角裁图：一个层做不到两样。
    private let flying = CALayer(), skin = CALayer()
    private let card = LandedCard()
    private var turn = 0
    private var leaving: Timer?
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        air.ignoresMouseEvents = true
        let sky = NSView()
        sky.wantsLayer = true
        sky.layer?.addSublayer(flying)
        air.contentView = sky
        rest.contentView = card
        LandedCard.dress(flying)
        LandedCard.trim(skin)
        flying.addSublayer(skin)
        card.onClick = { [weak self] in self?.vanish(); self?.onOpen?() }
        card.onHover = { [weak self] inside in if inside { self?.leaving?.invalidate() } else { self?.leaveSoon(after: 0.7) } }
        card.onDragEnd = { [weak self] in self?.vanish() }
    }

    private static func panel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // 连着截几张时，别把上一张的小卡片也截进去。
        panel.sharingType = .none
        return panel
    }

    /// 卡片的大小：保持原来的比例，不放大；太细太小的给个底，免得看不见、点不到。
    static func size(for picture: CGSize) -> CGSize {
        let k = min(1, roomiest.width / max(picture.width, 1), roomiest.height / max(picture.height, 1))
        return CGSize(width: max(smallest.width, (picture.width * k).rounded()), height: max(smallest.height, (picture.height * k).rounded()))
    }

    /// 截了大半个屏幕时不从原处飞：整块屏幕缩下去太夸张，改成从底边轻轻升起。
    static func flies(from rect: CGRect, on screen: CGRect) -> Bool { rect.width * rect.height < screen.width * screen.height * 0.4 }

    func show(_ picture: Picture, note: String) {
        turn += 1
        let mine = turn
        leaving?.invalidate()
        let screens = NSScreen.screens
        let origin = picture.rect.map { PlaceController.screenFrame(for: $0, mainHeight: screens.first?.frame.maxY ?? 0) }
        let mouse = NSEvent.mouseLocation
        guard let screen = screens.first(where: { screen in origin.map { screen.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? screen.frame.contains(mouse) }) ?? NSScreen.main else { return }

        let size = Self.size(for: origin?.size ?? CGSize(width: picture.image.width / 2, height: picture.image.height / 2)), ground = screen.visibleFrame
        let target = CGRect(x: (ground.midX - size.width / 2).rounded(), y: ground.minY + Self.gap, width: size.width, height: size.height)
        card.fill(picture, note: note, scale: screen.backingScaleFactor)
        rest.setFrame(target.insetBy(dx: -Self.margin, dy: -Self.margin), display: false)
        card.lay(CGRect(x: Self.margin, y: Self.margin, width: size.width, height: size.height))

        if let origin, !reduceMotion, Self.flies(from: origin, on: screen.frame) {
            rest.orderOut(nil)
            air.setFrame(screen.frame, display: false)
            func local(_ frame: CGRect) -> CGRect { frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            skin.contents = picture.image
            flying.frame = local(target)
            skin.frame = flying.bounds
            flying.shadowPath = LandedCard.outline(size)
            CATransaction.commit()
            air.orderFrontRegardless()
            CATransaction.begin()
            CATransaction.setCompletionBlock { MainActor.assumeIsolated { if mine == self.turn { self.settle(); self.air.orderOut(nil) } } }
            fly(from: local(origin), to: local(target))
            CATransaction.commit()
        } else {
            air.orderOut(nil)
            settle(rising: !reduceMotion)
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: "截图\(note)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func settle(rising: Bool = false) {
        rest.alphaValue = 1
        rest.orderFrontRegardless()
        card.showNote()
        if rising { card.move(from: -26, to: 0, fadingFrom: 0, to: 1, duration: 0.3) }
        leaveSoon(after: Self.stay)
    }

    private func leaveSoon(after delay: TimeInterval) {
        leaving?.invalidate()
        let mine = turn
        leaving = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { if self?.turn == mine { self?.sink() } } }
    }

    private func sink() {
        guard !card.isBusy else { leaveSoon(after: 0.7); return }
        let mine = turn
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { if mine == self.turn { self.vanish() } } }
        card.move(from: 0, to: reduceMotion ? 0 : -30, fadingFrom: 1, to: 0, duration: 0.24)
        CATransaction.commit()
    }

    func vanish() {
        turn += 1
        leaving?.invalidate()
        air.orderOut(nil)
        rest.orderOut(nil)
        for layer in [flying, skin] { layer.removeAllAnimations() }
        skin.contents = nil
        card.clear()
    }

    private func fly(from: CGRect, to: CGRect) {
        func animate(_ layer: CALayer, _ key: String, _ start: Any, _ end: Any) {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = start
            animation.toValue = end
            animation.duration = 0.4
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.72, 0.16, 1)
            layer.add(animation, forKey: key)
        }
        let wide = CGRect(origin: .zero, size: from.size), small = CGRect(origin: .zero, size: to.size)
        animate(flying, "position", CGPoint(x: from.midX, y: from.midY), CGPoint(x: to.midX, y: to.midY))
        animate(flying, "bounds", wide, small)
        animate(flying, "shadowPath", LandedCard.outline(from.size), LandedCard.outline(to.size))
        animate(flying, "shadowOpacity", 0, flying.shadowOpacity)
        animate(skin, "position", CGPoint(x: wide.midX, y: wide.midY), CGPoint(x: small.midX, y: small.midY))
        animate(skin, "bounds", wide, small)
        animate(skin, "cornerRadius", 0, LandedCard.radius)
    }
}

/// 停在底边的那张。点一下展开夕拾，按住能把原文件拖进别的应用。
@MainActor
final class LandedCard: NSView, NSDraggingSource {
    static let radius: CGFloat = 11
    static func outline(_ size: CGSize) -> CGPath {
        let r = min(radius, size.width / 2, size.height / 2)
        return CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: r, cornerHeight: r, transform: nil)
    }

    static func trim(_ layer: CALayer) {
        layer.contentsGravity = .resizeAspect
        layer.masksToBounds = true
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = CGColor(gray: 1, alpha: 0.28)
    }

    static func dress(_ layer: CALayer) {
        layer.shadowColor = .black
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: -6)
    }

    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onDragEnd: (() -> Void)?
    private(set) var isBusy = false
    private let base = CALayer(), face = CALayer(), badge = CALayer(), words = CATextLayer()
    private var url: URL?
    private var image: CGImage?
    private var pressed: NSPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        Self.dress(base)
        Self.trim(face)
        badge.backgroundColor = CGColor(gray: 0.12, alpha: 0.86)
        badge.cornerCurve = .continuous
        words.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        words.fontSize = 10.5
        words.alignmentMode = .center
        words.foregroundColor = CGColor(gray: 1, alpha: 0.95)
        layer?.addSublayer(base)
        base.addSublayer(face)
        base.addSublayer(badge)
        badge.addSublayer(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("刚截的图，按下展开夕拾")
    }

    required init?(coder: NSCoder) { fatalError() }

    func fill(_ picture: Landing.Picture, note: String, scale: CGFloat) {
        url = picture.url
        image = picture.image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.removeAllAnimations()
        base.opacity = 1
        face.contents = picture.image
        words.string = note
        for layer in [base, face, badge, words] { layer.contentsScale = scale }
        CATransaction.commit()
    }

    func lay(_ frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.frame = frame
        base.shadowPath = Self.outline(frame.size)
        face.frame = base.bounds
        // 图比卡片细长时，两边露出的底色。
        if let image {
            let fills = abs(CGFloat(image.width) / CGFloat(image.height) - frame.width / frame.height) < 0.04 * frame.width / frame.height
            face.backgroundColor = fills ? nil : CGColor(gray: 0.5, alpha: 0.35)
        }
        // 半挂在底边上，少遮一点图。
        badge.frame = CGRect(x: ((frame.width - 48) / 2).rounded(), y: -9, width: 48, height: 18)
        badge.cornerRadius = 9
        words.frame = CGRect(x: 0, y: 2, width: 48, height: 14)
        badge.opacity = 0
        CATransaction.commit()
    }

    func showNote() {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = 0.18
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badge.opacity = 1
        CATransaction.commit()
        badge.add(animation, forKey: "opacity")
    }

    func move(from: CGFloat, to: CGFloat, fadingFrom start: Float, to end: Float, duration: CFTimeInterval) {
        for (key, a, b) in [("transform.translation.y", from as Any, to as Any), ("opacity", start as Any, end as Any)] {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = a
            animation.toValue = b
            animation.duration = duration
            animation.timingFunction = end > start ? CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.24, 1) : CAMediaTimingFunction(name: .easeIn)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = end > start
            base.add(animation, forKey: key)
        }
    }

    func clear() {
        base.removeAllAnimations()
        face.contents = nil
        image = nil
        url = nil
        pressed = nil
        isBusy = false
    }

    // MARK: 鼠标

    /// 阴影那一圈不算卡片。
    override func hitTest(_ point: NSPoint) -> NSView? { base.frame.contains(convert(point, from: superview)) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: base.frame, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { if !isBusy { onHover?(false) } }
    override func mouseDown(with event: NSEvent) { pressed = convert(event.locationInWindow, from: nil); isBusy = true }

    override func mouseUp(with event: NSEvent) {
        guard pressed != nil else { return }
        pressed = nil
        isBusy = false
        if base.frame.contains(convert(event.locationInWindow, from: nil)) { onClick?() } else { onHover?(false) }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let start = pressed, hypot(point.x - start.x, point.y - start.y) > 4, let url, let image else { return }
        pressed = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(base.frame, contents: NSImage(cgImage: image, size: base.frame.size))
        base.opacity = 0
        beginDraggingSession(with: [item], event: event, source: self)
    }

    /// 只给副本，不把桌面上的原件挪走。
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isBusy = false
        onDragEnd?()
    }
}
