import AppKit
import ScrollCore

/// 归位：截图按 1:1 回到当初被截下的位置。
@MainActor
final class PlaceController {
    private let window: NSPanel
    private let canvas = FlippedView()
    private let veil = CALayer(), picture = CALayer(), note = CALayer()
    private var origin = CGRect.zero, target = CGRect.zero
    private(set) var isShown = false
    /// 静默测试时不真的显示。
    var isQuiet = false
    /// 截图属于另一块屏幕：不飞过去，直接在那边淡入。
    private var crossesScreens = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        canvas.wantsLayer = true
        window.contentView = canvas
        veil.backgroundColor = CGColor(gray: 0, alpha: 0.34)
        picture.shadowColor = .black
        picture.shadowOpacity = 0.35
        picture.shadowRadius = 22
        picture.shadowOffset = CGSize(width: 0, height: 12)
        for layer in [veil, picture, note] { canvas.layer?.addSublayer(layer) }
    }

    /// 截图记录的坐标原点在主屏左上角，这里换成 AppKit 的左下角。
    static func screenFrame(for rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.minY - rect.height, width: rect.width, height: rect.height)
    }

    /// 原来那块屏幕不在了，就放到当前屏幕中间，并如实说明。
    static func destination(for rect: CGRect, screens: [CGRect], current: CGRect) -> (frame: CGRect, screen: CGRect, isOriginal: Bool) {
        let frame = screenFrame(for: rect, mainHeight: screens.first?.maxY ?? current.maxY)
        if let home = screens.first(where: { $0.insetBy(dx: -1, dy: -1).contains(frame) }) { return (frame, home, true) }
        let k = min(1, current.width * 0.92 / rect.width, current.height * 0.86 / rect.height), size = CGSize(width: rect.width * k, height: rect.height * k)
        return (CGRect(x: current.midX - size.width / 2, y: current.midY - size.height / 2, width: size.width, height: size.height), current, false)
    }

    func show(_ image: CGImage, rect: CGRect, from start: CGRect, on screen: NSScreen?, level: NSWindow.Level) {
        guard let current = screen ?? NSScreen.main else { return }
        let place = Self.destination(for: rect, screens: NSScreen.screens.map(\.frame), current: current.frame)
        isShown = true
        window.level = level
        // 默认每块显示器各有自己的空间，一个窗口跨不了两块屏，所以只铺目标那一块。
        window.setFrame(place.screen, display: false)
        crossesScreens = place.screen != current.frame
        origin = local(start)
        target = local(place.frame)
        let scale = NSScreen.screens.first { $0.frame == place.screen }?.backingScaleFactor ?? current.backingScaleFactor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veil.frame = canvas.bounds
        picture.contents = image
        picture.frame = target
        picture.shadowPath = CGPath(rect: picture.bounds, transform: nil)
        paintNote(place.isOriginal ? "截下时就在这里，按空格收回" : "原来的屏幕不在，先放在中间，按空格收回", below: target, within: local(place.screen), scale: scale)
        CATransaction.commit()

        window.alphaValue = 1
        if !isQuiet { window.orderFrontRegardless() }
        guard !reduceMotion else { return }
        if crossesScreens { fade(picture, from: 0, to: 1, duration: 0.16) } else { fly(from: origin, to: target, duration: 0.23) }
        fade(veil, from: 0, to: 1, duration: 0.16)
        fade(note, from: 0, to: 1, duration: 0.2, delay: 0.14)
    }

    /// 飞回卷里。
    func fold(completion: @escaping () -> Void) {
        guard isShown else { completion(); return }
        guard !reduceMotion else { dismiss(); completion(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { self.dismiss(); completion() } }
        if crossesScreens { fade(picture, from: 1, to: 0, duration: 0.14) } else { fly(from: target, to: origin, duration: 0.18) }
        fade(veil, from: 1, to: 0, duration: 0.16)
        fade(note, from: 1, to: 0, duration: 0.06)
        CATransaction.commit()
    }

    func dismiss() {
        guard isShown else { return }
        isShown = false
        window.orderOut(nil)
        for layer in [veil, picture, note] { layer.removeAllAnimations() }
        picture.contents = nil
    }

    private func local(_ frame: CGRect) -> CGRect { canvas.convert(window.convertFromScreen(frame), from: nil) }

    private func fly(from: CGRect, to: CGRect, duration: CFTimeInterval) {
        let move = CABasicAnimation(keyPath: "position"), size = CABasicAnimation(keyPath: "bounds"), shade = CABasicAnimation(keyPath: "shadowPath")
        move.fromValue = CGPoint(x: from.midX, y: from.midY)
        move.toValue = CGPoint(x: to.midX, y: to.midY)
        size.fromValue = CGRect(origin: .zero, size: from.size)
        size.toValue = CGRect(origin: .zero, size: to.size)
        shade.fromValue = CGPath(rect: CGRect(origin: .zero, size: from.size), transform: nil)
        shade.toValue = CGPath(rect: CGRect(origin: .zero, size: to.size), transform: nil)
        for animation in [move, size, shade] {
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.24, 1)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            picture.add(animation, forKey: animation.keyPath)
        }
    }

    private func fade(_ layer: CALayer, from: Float, to: Float, duration: CFTimeInterval, delay: CFTimeInterval = 0) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.beginTime = CACurrentMediaTime() + delay
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: "opacity")
    }

    private func paintNote(_ text: String, below rect: CGRect, within screen: CGRect, scale: CGFloat) {
        guard let (image, size) = SmallText.image(text, size: 13, weight: .medium, color: CGColor(gray: 1, alpha: 1), scale: scale) else { return }
        let pill = CGSize(width: size.width + 28, height: 30)
        let context = CGContext(data: nil, width: Int(pill.width * scale), height: Int(pill.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.scaleBy(x: scale, y: scale)
        context?.setFillColor(Palette.color(0x13303A))
        context?.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: pill), cornerWidth: 15, cornerHeight: 15, transform: nil))
        context?.fillPath()
        context?.draw(image, in: CGRect(x: 14, y: (pill.height - size.height) / 2, width: size.width, height: size.height))
        note.contents = context?.makeImage()
        // 下面放不下就放到图里面靠底的位置。
        let y = rect.maxY + 14 + pill.height < screen.maxY - 8 ? rect.maxY + 14 : rect.maxY - pill.height - 14
        note.frame = CGRect(x: min(max(rect.midX - pill.width / 2, screen.minX + 12), screen.maxX - pill.width - 12), y: y, width: pill.width, height: pill.height)
    }
}
