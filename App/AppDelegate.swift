import AppKit
import ScrollCore
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let preferences: Preferences
    private let pasteboard: NSPasteboard
    private let directory: URL
    private var library: Library!
    private var controller: PanelController!
    private var monitor: PasteboardMonitor!
    private var watcher: ScreenshotWatcher?
    private let landing = Landing()
    private let thumbnail: SystemThumbnail
    /// 演示和测试不许动系统设置，也不在屏幕上露脸。
    private let isReal: Bool
    private var interrupt: DispatchSourceSignal?
    private var folderTimer: Timer?
    private let hotKey = HotKey()
    private var status: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var pruneTimer: Timer?
    let model = SettingsModel()

    /// 演示用自己的目录、剪贴板和偏好，不碰真实数据。
    init(directory: URL? = nil, pasteboard: NSPasteboard = .general, preferences: Preferences = .shared, takesOver: Bool = true) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "Xishi")
        self.pasteboard = pasteboard
        self.preferences = preferences
        isReal = takesOver
        thumbnail = SystemThumbnail(preferences: preferences)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            library = Library(store: try ClipStore(directory: directory))
        } catch {
            let alert = NSAlert()
            alert.messageText = "打不开历史记录"
            alert.informativeText = "\(directory.path)\n\(error)"
            alert.addButton(withTitle: "在访达中显示")
            alert.addButton(withTitle: "退出")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([directory]) }
            NSApp.terminate(nil)
            return
        }
        library.recognizesText = preferences.recognizesText
        DragOut.clean()
        controller = PanelController(library: library, paster: Paster(pasteboard: pasteboard, preferences: preferences), skin: preferences.skin)
        controller.docksToBottom = preferences.docksToBottom
        controller.onOpenSettings = { [weak self] in self?.openSettings() }
        monitor = PasteboardMonitor(pasteboard: pasteboard, preferences: preferences)
        monitor.onCapture = { [weak self] capture in self?.receive(capture) }
        monitor.onState = { [weak self] _ in self?.refreshStatus() }
        landing.onOpen = { [weak self] in self?.openPanel() }
        // 更新时是被信号结束的，默认会直接消失，来不及把系统设置还回去。
        signal(SIGTERM, SIG_IGN)
        interrupt = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        interrupt?.setEventHandler { NSApp.terminate(nil) }
        interrupt?.resume()
        hotKey.onPress = { [weak self] in self?.controller.toggle() }
        makeStatusItem()
        connectSettings()

        Task {
            await prune()
            if preferences.guidesTaken < Guide.takesBeforeLeaving { library.guides = Guide.clips(shortcut: preferences.shortcut.label) }
            await library.start()
            if preferences.hasStarted { begin() } else { openWelcome() }
        }
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3_600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { _ = Task { await self?.prune() } } }
    }

    /// 用户点了“开始”之后才记录任何东西。
    private func begin() {
        hotKey.register(preferences.shortcut)
        monitor.start()
        if preferences.collectsScreenshots { watchScreenshots() }
        refreshStatus()
    }

    private func receive(_ capture: Capture) {
        Task {
            await library.add(capture)
            if capture.image != nil { await trimPictures() }
            if let count = try? await library.store.count(), count > 8 { library.guides = [] }
        }
    }

    /// 图片占得太多时从最旧的开始清，文字不受影响。
    private func trimPictures() async {
        guard preferences.pictureLimit > 0, let removed = try? await library.store.trimPictures(to: preferences.pictureLimit * 1_000_000_000), removed > 0 else { return }
        DragOut.clean()
        await library.reload()
    }

    private func prune() async {
        await trimPictures()
        guard preferences.keepDays > 0 else { return }
        let removed = try? await library.store.prune(before: .now.addingTimeInterval(-Double(preferences.keepDays) * 86_400))
        if let removed, removed > 0 { DragOut.clean(); await library.reload() }
    }

    // MARK: 截图

    private func watchScreenshots() {
        watcher?.stop()
        let folder = ScreenshotFolder.current()
        let watcher = ScreenshotWatcher(folder: folder) { [weak self] shot in
            guard let capture = ScreenshotWatcher.capture(shot) else { return }
            let picture = Landing.Picture(url: shot.url, rect: shot.attributes.rect)
            Task { @MainActor in self?.arrive(shot, capture, picture) }
        }
        watcher.start { [weak self] result in
            Task { @MainActor in
                if case .success = result { self?.catchUp(in: folder) }
                if case .failure = result { self?.model.screenshotProblem = "打不开“\(FileManager.default.displayName(atPath: folder.path))”，请在系统设置的“文件与文件夹”里允许夕拾访问。" } else { self?.model.screenshotProblem = nil }
            }
        }
        self.watcher = watcher
        model.screenshotFolder = folder
        // 用户可能在 ⇧⌘5 的选项里换了存储位置，系统不会通知。
        folderTimer?.invalidate()
        folderTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if ScreenshotFolder.current() != folder { self.watchScreenshots() }
                if self.isReal, self.thumbnail.wasTakenBack {
                    self.preferences.thumbnailBefore = nil
                    self.preferences.takesOverScreenshots = false
                    self.model.takesOverScreenshots = false
                }
            }
        }
        folderTimer?.tolerance = 2
        if isReal { if preferences.takesOverScreenshots { thumbnail.hide() } else { thumbnail.restore() } }
    }

    /// 刚截下的一张：收进来，放上剪贴板，再从截的地方落到屏幕底边露一下。
    private func arrive(_ shot: ScreenshotWatcher.Shot, _ capture: Capture, _ picture: Landing.Picture?) {
        guard monitor.state != .paused else { return }
        preferences.screenshotsSeen = .now
        let copied = preferences.copiesScreenshots && PasteboardWriter().write(capture.clip, payloads: [], image: shot.url, plainTextOnly: false, to: pasteboard)
        receive(capture)
        // 系统的缩略图还开着，或者面板正开着能直接看见它进来，就不用再露一次。
        guard isReal, preferences.takesOverScreenshots, !controller.isOpen, let picture else { return }
        landing.show(picture, note: copied ? "已拷贝" : "已收下")
    }

    /// App 没开着（重启、更新）那段时间截的图，回来时补收。暂停期间的不算。
    private func catchUp(in folder: URL) {
        let seen = preferences.screenshotsSeen ?? .now.addingTimeInterval(-86_400), since = min(seen, .now)
        preferences.screenshotsSeen = .now
        Task.detached {
            let captures = ScreenshotWatcher.recent(in: folder, since: since, limit: 20).reversed().compactMap { ScreenshotWatcher.capture($0) }
            guard !captures.isEmpty else { return }
            for capture in captures { await self.library.add(capture, announce: false) }
            await self.library.reload()
        }
    }

    private func collectRecentScreenshots() {
        let folder = ScreenshotFolder.current()
        Task.detached {
            let captures = ScreenshotWatcher.recent(in: folder, since: .now.addingTimeInterval(-7 * 86_400), limit: 12).reversed().compactMap { ScreenshotWatcher.capture($0) }
            for capture in captures { await self.library.add(capture, announce: false) }
            await self.library.reload()
        }
    }

    // MARK: 菜单栏

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Glyph.menuBar
        item.button?.setAccessibilityLabel("夕拾")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        status = item
    }

    private func refreshStatus() {
        status?.button?.appearsDisabled = monitor.state != .running
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, key: String = "", _ action: Selector?) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        if monitor.state == .blocked {
            add("系统没有允许读取剪贴板", nil)
            add("打开系统设置…", #selector(openPrivacySettings))
            menu.addItem(.separator())
        }
        add("展开    \(preferences.shortcut.label)", #selector(openPanel))
        menu.addItem(.separator())
        if preferences.hasStarted { add(monitor.state == .paused ? "继续记录" : "暂停记录", #selector(togglePause)) }
        add("设置…", key: ",", #selector(openSettings))
        add("检查更新…", #selector(openReleases))
        menu.addItem(.separator())
        add("退出夕拾", key: "q", #selector(quit))
    }

    @objc private func openPanel() {
        guard preferences.hasStarted else { openWelcome(); return }
        // 等菜单收起来，否则焦点会被它拿回去。
        DispatchQueue.main.async { self.controller.open() }
    }

    /// 暂停就是什么都不记，截图也一样。暂停期间截的图，继续后也不补收。
    @objc private func togglePause() {
        if monitor.state == .paused {
            monitor.start()
            preferences.screenshotsSeen = .now
            if preferences.collectsScreenshots { watchScreenshots() }
        } else {
            monitor.stop()
            // 暂停期间截的图以后也不补收。
            preferences.screenshotsSeen = .distantFuture
            stopWatchingScreenshots()
        }
    }

    private func stopWatchingScreenshots() {
        watcher?.stop()
        watcher = nil
        folderTimer?.invalidate()
        folderTimer = nil
        if isReal { thumbnail.restore() }
    }
    /// 夕拾自己不联网，所以不会主动去查，只替用户在浏览器里打开下载页。
    @objc private func openReleases() { NSWorkspace.shared.open(Release.page) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openPrivacySettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!) }

    /// `screenshotsSeen` 不在这里推到现在：万一有没收到的，下次打开还能补上。
    func applicationWillTerminate(_ notification: Notification) { if isReal { thumbnail.restore() } }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openPanel()
        return false
    }

    // MARK: 设置

    private func connectSettings() {
        model.load(preferences)
        // 第一次打开时默认勾上，用户点“开始”才真的登记。
        model.launchesAtLogin = preferences.hasStarted ? SMAppService.mainApp.status == .enabled : true
        model.screenshotFolder = ScreenshotFolder.current()
        model.apply = { [weak self] change in self?.apply(change) }
        controller.onTaken = { [weak self] in
            guard let self else { return }
            preferences.guidesTaken += 1
            if preferences.guidesTaken >= Guide.takesBeforeLeaving { library.guides = [] }
        }
    }

    private func apply(_ change: SettingsModel.Change) {
        switch change {
        case .shortcut(let shortcut):
            preferences.shortcut = shortcut
            if preferences.hasStarted { model.shortcutProblem = hotKey.register(shortcut) ? nil : "这个组合用不了，换一个试试。" }
        case .recording(let active): if active { hotKey.unregister() } else if preferences.hasStarted { hotKey.register(preferences.shortcut) }
        case .screenshots(let on):
            // 关着那段时间截的不补收。
            if on, !preferences.collectsScreenshots { preferences.screenshotsSeen = .now }
            preferences.collectsScreenshots = on
            if on, preferences.hasStarted, monitor.state != .paused { watchScreenshots() } else { stopWatchingScreenshots() }
        case .takesOverScreenshots(let on):
            preferences.takesOverScreenshots = on
            if isReal, watcher != nil { if on { thumbnail.hide() } else { thumbnail.restore() } }
        case .copiesScreenshots(let on): preferences.copiesScreenshots = on
        case .pastesDirectly(let on): preferences.pastesDirectly = on
        case .askForPasting(let id): _ = Paster.isAllowed(for: id, prompt: true)
        case .recognizesText(let on): preferences.recognizesText = on; library.recognizesText = on
        case .docksToBottom(let on): preferences.docksToBottom = on; controller.docksToBottom = on
        case .skin(let skin): preferences.skin = skin; controller.wear(skin)
        case .keepDays(let days): preferences.keepDays = days; Task { await prune() }
        case .pictureLimit(let limit): preferences.pictureLimit = limit; Task { await trimPictures(); await measurePictures() }
        case .ignored(let list): preferences.ignoredApps = list
        case .launchesAtLogin(let on):
            guard isReal else { return }
            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { model.launchesAtLogin = SMAppService.mainApp.status == .enabled }
        case .clear: Task { try? await library.store.deleteAll(); DragOut.clean(); await library.reload() }
        case .start:
            preferences.hasStarted = true
            // 正在处理这个窗口里的点击，下一拍再关。
            DispatchQueue.main.async { self.settingsWindow?.close() }
            if preferences.collectsScreenshots { collectRecentScreenshots() }
            begin()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.controller.open() }
        }
    }

    /// 窗口关了但还被持有时，SwiftUI 不会收尾：正在录的快捷键会一直占着键盘，热键也不恢复。
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        window.contentViewController = nil
        settingsWindow = nil
    }

    @objc func openSettings() {
        // 登录项可能在系统设置里被改过，图片占用也一直在变，打开时重新看一眼。
        if isReal { model.launchesAtLogin = SMAppService.mainApp.status == .enabled }
        Task { await measurePictures() }
        show(SettingsView(model: model), title: "夕拾设置")
    }

    private func measurePictures() async { model.pictureBytes = (try? await library.store.pictureBytes()) ?? 0 }

    private func openWelcome() { show(WelcomeView(model: model), title: "") }

    private func show(_ view: some View, title: String) {
        settingsWindow?.close()
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = title.isEmpty ? [.titled, .closable, .fullSizeContentView] : [.titled, .closable]
        window.titlebarAppearsTransparent = title.isEmpty
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        settingsWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

/// 首次打开时排在卷上的几句话。它们本身就是示范。
/// 现在是哪一版，新版在哪里下载。
enum Release {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let page = URL(string: "https://github.com/fancyecho/Xishi/releases/latest")!
}

enum Guide {
    static let takesBeforeLeaving = 5

    static func clips(shortcut: String) -> [Clip] {
        let lines = ["复制过的，都在这里。", "左右键挑一件，回车拿走。", "到了地方，按 ⌘V 贴下。", "空格，让截图回到原处。", "常用的，按 ⌘P 固定。", "直接打字，就能找。", "\(shortcut) 随时展开。"]
        return lines.enumerated().map { Clip(id: -Int64($0.offset + 1), kind: .text, text: $0.element, appID: Bundle.main.bundleIdentifier, appName: "夕拾", createdAt: .now) }
    }
}

/// 菜单栏图标：和 App 图标同一个造型，两张错开叠放的卡片，前面那张落着半个太阳。
@MainActor
enum Glyph {
    static let menuBar: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let back = CGRect(x: 2, y: 5, width: 10, height: 11), front = CGRect(x: 6, y: 2, width: 10, height: 11)
            let radius: CGFloat = 2.1, gap: CGFloat = 1.5
            func card(_ rect: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil) }
            // 太阳下面留 1pt 卡片底边：直接开到边上会被看成缺口。
            let sun = CGMutablePath()
            sun.addArc(center: CGPoint(x: front.midX, y: front.minY + 1), radius: 3.5, startAngle: 0, endAngle: .pi, clockwise: false)
            sun.closeSubpath()
            context.setFillColor(.black)
            context.addPath(card(back, radius).subtracting(card(front.insetBy(dx: -gap, dy: -gap), radius + gap)))
            context.addPath(card(front, radius).subtracting(sun))
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
