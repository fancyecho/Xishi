import AppKit
import QuartzCore

/// 每帧叫一次。窗口在屏幕上时跟着显示器刷新走；不在屏幕上（静默测试）时用普通定时器。
@MainActor
final class Ticker {
    private var link: CADisplayLink?, timer: Timer?
    private let onTick: (CFTimeInterval) -> Void
    var isRunning: Bool { link != nil || timer != nil }

    init(_ onTick: @escaping (CFTimeInterval) -> Void) { self.onTick = onTick }

    func start(on view: NSView) {
        guard !isRunning else { return }
        if view.window?.isVisible == true {
            let link = view.displayLink(target: self, selector: #selector(fire(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.onTick(CACurrentMediaTime()) } }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    func stop() {
        link?.invalidate()
        timer?.invalidate()
        link = nil
        timer = nil
    }

    @objc private func fire(_ link: CADisplayLink) { onTick(link.targetTimestamp) }
}
