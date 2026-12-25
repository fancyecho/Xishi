import AppKit
import ScrollCore

/// 不激活自己的应用，也能接收键盘。
final class ScrollPanel: NSPanel {
    var onCommand: ((NSEvent) -> Bool)?
    weak var queryField: QueryField?

    init() {
        // `.nonactivatingPanel` 必须在创建时就带上，事后再加会和窗口服务器的状态对不上。
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onCommand?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// 点在卷面以外：先收起。正常情况下透明处的点击会直接落到下面的窗口，这里是兜底。
    var isOutside: ((CGPoint) -> Bool)?
    var onOutsideClick: (() -> Void)?

    var onCommandHeld: ((Bool) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { onCommandHeld?(event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command) }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type), isOutside?(event.locationInWindow) == true { onOutsideClick?(); return }
        super.sendEvent(event)
    }

    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        if let queryField, object as AnyObject? === queryField { return queryField.fieldEditor() }
        return super.fieldEditor(createFlag, for: object)
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate, SurfaceDelegate {
    let library: Library
    let panel = ScrollPanel()
    private(set) var board: any HistorySurface
    /// 收拢的动画在这个不接收键盘的窗口里播，焦点当场就还给原来的应用。
    private let ghost: NSPanel
    private lazy var place = PlaceController()
    private let paster: Paster
    private var removed: [Clip] = []
    var onOpenSettings: (() -> Void)?
    /// 首次打开时排在卷上的几句话；不入库。
    var onTaken: (() -> Void)?

    private(set) var isOpen = false
    /// 静默测试：走完整的流程，但不显示窗口，也不碰键盘焦点。
    var isQuiet = false { didSet { place.isQuiet = isQuiet } }

    init(library: Library, paster: Paster, skin: Skin = .scroll) {
        self.library = library
        self.paster = paster
        board = Self.make(skin, library: library)
        ghost = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        ghost.level = .statusBar
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hasShadow = false
        ghost.ignoresMouseEvents = true
        ghost.animationBehavior = .none
        ghost.collectionBehavior = panel.collectionBehavior
        ghost.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onCommand = { [weak self] in self?.command($0) ?? false }
        panel.isOutside = { [weak self] point in
            guard let self, isOpen, !place.isShown else { return false }
            return !board.covers(point)
        }
        panel.onCommandHeld = { [weak self] in (self?.board as? TideSurface)?.showsNumbers = $0 }
        panel.onOutsideClick = { [weak self] in self?.close() }
        install()
        library.onChange = { [weak self] in
            guard let self else { return }
            board.rebuild(arrived: $0)
            board.setCount(library.query.isEmpty ? "" : library.clips.isEmpty ? "没有" : "\(library.clips.count) 件")
        }
    }

    // MARK: 主题

    private static func make(_ skin: Skin, library: Library) -> any HistorySurface {
        skin == .tide ? TideSurface(library: library) : Board(library: library)
    }

    private func install() {
        panel.contentView = board
        panel.queryField = board.field
        board.surfaceDelegate = self
        board.field.onEscape = { [weak self] in self?.escape() }
        library.onImage = { [weak self] in self?.board.pictureReady($0) }
    }

    /// 只对长卷有意义；Tide 总是贴底。
    var docksToBottom = true { didSet { (board as? Board)?.docksToBottom = docksToBottom } }

    func wear(_ skin: Skin) {
        if isOpen { close() }
        reclaimBoard()
        board = Self.make(skin, library: library)
        (board as? Board)?.docksToBottom = docksToBottom
        install()
        board.rebuild(arrived: nil)
    }

    // MARK: 开合

    func toggle() { isOpen ? close() : open() }

    /// 鼠标在哪块屏幕就开在哪块。
    private var screen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? .main
    }

    func open() {
        guard !isOpen, let screen else { return }
        if isRetiring { finishRetiring?() }
        reclaimBoard()
        isOpen = true
        removed = []
        board.isHidden = false
        panel.setFrame(screen.frame, display: false)
        board.prepare(size: screen.frame.size, scale: screen.backingScaleFactor)
        // 先占住键盘再显示：热键之后马上打的第一个字也要收到。
        panel.makeFirstResponder(board.field)
        board.appear()
        guard !isQuiet else { return }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        // 截图还摆在原处时收起，卷面本来就看不见，不必再闪一下。
        let wasAway = place.isShown
        place.dismiss()
        board.isHidden = false
        commitRemovals()
        if board.leavesInPlace, !wasAway { retire(taking: false); return }
        guard !board.reduceMotion, !wasAway else { panel.orderOut(nil); board.disappear(); return }
        moveToGhost()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.09; ghost.animator().alphaValue = 0 }, completionHandler: { MainActor.assumeIsolated { self.reclaimBoard() } })
    }

    /// 就地退场：很短，期间一有按键就立刻结束，把键盘还回去。
    private func retire(taking: Bool, then finish: (() -> Void)? = nil) {
        isRetiring = true
        let end = { [weak self] in
            guard let self, isRetiring else { return }
            isRetiring = false
            panel.orderOut(nil)
            board.disappear()
            library.trim()
            finish?()
        }
        finishRetiring = end
        board.leave(taking: taking && !board.reduceMotion, completion: end)
    }

    private var isRetiring = false
    private var finishRetiring: (() -> Void)?

    /// 内容换到动画窗口，主面板立刻退场，键盘当场回到原来的应用。
    private func moveToGhost() {
        ghost.setFrame(panel.frame, display: false)
        ghost.alphaValue = 1
        ghost.contentView = board
        if !isQuiet { ghost.orderFrontRegardless() }
        panel.orderOut(nil)
    }

    private func reclaimBoard() {
        guard board.window !== panel else { return }
        ghost.orderOut(nil)
        board.disappear()
        panel.contentView = board
        library.trim()
    }

    func windowDidResignKey(_ notification: Notification) {
        // 玻璃和选中状态都依赖键盘焦点，失去焦点就收起。
        if isRetiring { finishRetiring?(); return }
        if isOpen, board.window === panel, panel.alphaValue > 0 { close() }
    }

    private func escape() {
        if place.isShown { place.dismiss(); board.isHidden = false; return }
        if !board.field.shownText.isEmpty {
            board.clearQuery()
            board.queryChanged("", composing: false)
        } else if board.stage != .row {
            board.go(to: .row)
        } else {
            close()
        }
    }

    // MARK: 键盘

    private func command(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.contains(.command), let key = event.charactersIgnoringModifiers else { return false }
        if place.isShown { return true }
        switch key {
        case "=", "+": board.zoomBy(1)
        case "-", "_": board.zoomBy(-1)
        case "0": board.go(to: .row)
        case "c": copyWithoutClosing()
        case "z": undoRemoval()
        case "p": board.pinSelected()
        case ",": close(); onOpenSettings?()
        case "w": close()
        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            if let clip = board.visibleClip(number: Int(key)!) { surface(take: clip, plainText: flags.contains(.shift)) }
        default: return false
        }
        return true
    }

    // MARK: 取走

    func surface(take clip: Clip, plainText: Bool) {
        guard isOpen else { return }
        if place.isShown { place.dismiss(); board.isHidden = false }
        Task {
            guard await write(clip, plainText: plainText), isOpen else { return }
            isOpen = false
            commitRemovals()
            onTaken?()
            if board.leavesInPlace {
                retire(taking: true) { [paster] in paster.pasteIfAllowed() }
                return
            }
            moveToGhost()
            paster.pasteIfAllowed()
            board.leave(taking: true) {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.09; self.ghost.animator().alphaValue = 0 }, completionHandler: { MainActor.assumeIsolated { if !self.isOpen { self.reclaimBoard() } } })
            }
        }
    }

    private func write(_ clip: Clip, plainText: Bool) async -> Bool {
        let payloads = (try? await library.store.payloads(for: clip.id)) ?? []
        // 文件的预览图只是给人看的，粘贴出去的是文件本身。
        let image = clip.kind == .image ? clip.imageFile.map { library.store.url(forFile: $0) } : nil
        return PasteboardWriter().write(clip, payloads: payloads, image: image, plainTextOnly: plainText, to: paster.pasteboard)
    }

    private func copyWithoutClosing() {
        guard let clip = board.selectedClip else { return }
        Task { _ = await write(clip, plainText: false) }
    }

    // MARK: 删除与撤销

    /// 先从卷上拿掉，收起时才真的抹掉，期间 ⌘Z 可以要回来。
    func surface(delete clip: Clip) {
        removed.append(clip)
        library.hide(clip.id)
    }

    /// 再按一次就取消，所以不用另外的撤销。
    func surface(togglePin clip: Clip) {
        Task {
            await library.togglePin(clip)
            Spoken.announce(clip.pinnedAt == nil ? "已固定到常用" : "不再固定")
        }
    }

    private func undoRemoval() { if let clip = removed.popLast() { library.unhide(clip.id) } }

    private func commitRemovals() {
        let ids = removed.map(\.id)
        removed = []
        if !ids.isEmpty { Task { await library.remove(ids) } }
    }

    func surface(reveal clip: Clip) {
        Task {
            let payloads = (try? await library.store.payloads(for: clip.id)) ?? []
            let urls = payloads.filter { $0.type == "public.file-url" }.compactMap { URL(dataRepresentation: $0.data, relativeTo: nil) }
            close()
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    func surfaceWantsMore() { library.loadMore() }

    // MARK: 归位

    func surface(returnToPlace clip: Clip, picture: CGImage, from frame: CGRect) {
        if place.isShown {
            place.fold { [board] in board.isHidden = false }
            return
        }
        guard let rect = clip.screenRect else { return }
        place.show(picture, rect: rect, from: frame, on: panel.screen, level: panel.level)
        // 面板还占着键盘，只是看不见。
        board.isHidden = true
        panel.makeFirstResponder(board.field)
    }

    // MARK: 拖出

    func surface(dragItemsFor clip: Clip) -> [NSDraggingItem] {
        DragOut.items(for: clip, library: library)
    }

    func surfaceDidEndDragging(dropped: Bool) { if dropped { close() } else if !panel.isKeyWindow { panel.makeKey() } }
}

/// 拖出去时，图片是文件，文字是文字。
@MainActor
enum DragOut {
    static func items(for clip: Clip, library: Library) -> [NSDraggingItem] {
        switch clip.kind {
        case .image:
            guard let name = clip.imageFile, let url = exported(library.store.url(forFile: name), clip: clip) else { return [] }
            return [NSDraggingItem(pasteboardWriter: url as NSURL)]
        case .file:
            // 用原始地址，不拿文件名去拼：几个文件可能来自不同文件夹。还没取来就先不让拖。
            return (library.fileURLs(of: clip) ?? []).map { NSDraggingItem(pasteboardWriter: $0 as NSURL) }
        case .link:
            guard let url = Classifier.link(in: clip.text) else { return [NSDraggingItem(pasteboardWriter: clip.text as NSString)] }
            return [NSDraggingItem(pasteboardWriter: url as NSURL)]
        default:
            // 全文还没取来就先不让拖，下一次移动再试，免得拖出去的是半截。
            guard let text = library.fullText(of: clip) else { return [] }
            return [NSDraggingItem(pasteboardWriter: text as NSString)]
        }
    }

    private static let shelf = FileManager.default.temporaryDirectory.appending(path: "xishi-drag")

    /// 拖出去过的副本也要跟着记录一起抹掉。不给编号就全清。
    static func clean(_ ids: [Int64]? = nil) {
        for url in ids?.map({ shelf.appending(path: "\($0)") }) ?? [shelf] { try? FileManager.default.removeItem(at: url) }
    }

    /// 给拖出去的图片一个看得懂的文件名，而不是内部编号。
    private static func exported(_ source: URL, clip: Clip) -> URL? {
        let folder = shelf.appending(path: "\(clip.id)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = clip.isScreenshot ? (clip.title ?? "截图 \(formatter.string(from: clip.createdAt)).\(source.pathExtension)") : "图片 \(formatter.string(from: clip.createdAt)).\(source.pathExtension)"
        let target = folder.appending(path: name)
        if !FileManager.default.fileExists(atPath: target.path) {
            // 给副本，不给硬链接：接收方原地改写时不能连累原件。同一卷上是克隆，不多占空间。
            guard (try? FileManager.default.copyItem(at: source, to: target)) != nil else { return nil }
        }
        return target
    }
}
