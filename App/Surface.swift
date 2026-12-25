import AppKit
import ScrollCore

/// 主题。换的是样子和手感，历史、搜索、归位这些都共用。
enum Skin: String, CaseIterable {
    case tide, scroll

    var title: String { self == .tide ? "Tide" : "长卷" }
}

/// 面板控制器眼里的“界面”，每个主题各写一个。
@MainActor
protocol HistorySurface: NSView {
    var surfaceDelegate: SurfaceDelegate? { get set }
    var field: QueryField { get }
    var selectedClip: Clip? { get }
    var stage: Stage { get }
    /// 系统玻璃离开键盘焦点会变灰，用了它的主题要在原面板里退场，不能搬去别的窗口。
    var leavesInPlace: Bool { get }

    func prepare(size: CGSize, scale: CGFloat)
    func appear()
    func disappear()
    /// 退场动画。`taking` 为真时选中的那件被拿走。
    func leave(taking: Bool, completion: @escaping () -> Void)
    func rebuild(arrived: Clip?)
    func setCount(_ text: String)
    func queryChanged(_ text: String, composing: Bool)
    func clearQuery()
    /// 窗口坐标里的这一点是不是落在界面上。
    func covers(_ point: CGPoint) -> Bool

    func step(_ delta: Int)
    func stepLine(_ delta: Int)
    func selectEdge(last: Bool)
    func visibleClip(number: Int) -> Clip?
    func go(to stage: Stage)
    func zoomBy(_ delta: Int)
    func space()
    func take(plainText: Bool)
    func deleteSelected()
    /// 固定到“常用”，或者取消。
    func pinSelected()
    func hidePill()
    /// 某件的图片解码好了。
    func pictureReady(_ id: Int64)
}

extension HistorySurface {
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

@MainActor
protocol SurfaceDelegate: AnyObject {
    func surface(take clip: Clip, plainText: Bool)
    func surface(returnToPlace clip: Clip, picture: CGImage, from frame: CGRect)
    func surface(delete clip: Clip)
    func surface(togglePin clip: Clip)
    func surface(reveal clip: Clip)
    func surface(dragItemsFor clip: Clip) -> [NSDraggingItem]
    func surfaceDidEndDragging(dropped: Bool)
    func surfaceWantsMore()
}

/// 右键菜单，各主题共用。
@MainActor
enum ClipMenu {
    static func make(for clip: Clip, on surface: any HistorySurface) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String, _ action: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(BlockTarget.fire), keyEquivalent: key), target = BlockTarget(action)
            item.target = target
            item.representedObject = target
            menu.addItem(item)
        }
        add("拷贝", "\r") { [weak surface] in surface?.take(plainText: false) }
        if clip.kind != .image, clip.kind != .file { add("拷贝为纯文本", "") { [weak surface] in surface?.take(plainText: true) } }
        if clip.isScreenshot, clip.screenRect != nil { add("放回截下的位置", " ") { [weak surface] in surface?.space() } }
        if clip.kind == .file { add("在访达中显示", "") { [weak surface] in surface?.surfaceDelegate?.surface(reveal: clip) } }
        menu.addItem(.separator())
        if clip.id > 0 { add(clip.pinnedAt == nil ? "固定到常用" : "不再固定", "p") { [weak surface] in surface?.pinSelected() } }
        add("删除", "\u{8}") { [weak surface] in surface?.deleteSelected() }
        return menu
    }
}

final class BlockTarget: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

/// 旁白念的话。
@MainActor
enum Spoken {
    static func words(for clip: Clip, time: TimeWords) -> String {
        let kind: String = switch clip.kind {
        case .image: clip.isScreenshot ? "截图" : "图片"
        case .link: "链接"
        case .code, .json: "代码"
        case .color: "颜色"
        case .file: "文件"
        case .text: ""
        }
        let body = clip.kind == .image ? String((clip.recognizedText ?? "").prefix(60)) : String(clip.text.prefix(120))
        return [clip.pinnedAt == nil ? "" : "常用", kind, body, clip.appName, time.short(clip.createdAt)].filter { !$0.isEmpty }.joined(separator: "，")
    }

    static func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
