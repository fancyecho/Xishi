import AppKit
import ApplicationServices
import Carbon
import ScrollCore

/// 用户的选择。
@MainActor
final class Preferences {
    static let shared = Preferences(defaults: .standard)
    let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    var hasStarted: Bool { get { defaults.bool(forKey: "hasStarted") } set { defaults.set(newValue, forKey: "hasStarted") } }
    var collectsScreenshots: Bool { get { defaults.bool(forKey: "collectsScreenshots") } set { defaults.set(newValue, forKey: "collectsScreenshots") } }
    var pastesDirectly: Bool { get { defaults.bool(forKey: "pastesDirectly") } set { defaults.set(newValue, forKey: "pastesDirectly") } }
    var recognizesText: Bool { get { defaults.object(forKey: "recognizesText") as? Bool ?? true } set { defaults.set(newValue, forKey: "recognizesText") } }
    var skin: Skin { get { defaults.string(forKey: "skin").flatMap(Skin.init) ?? .tide } set { defaults.set(newValue.rawValue, forKey: "skin") } }
    var docksToBottom: Bool { get { defaults.object(forKey: "docksToBottom") as? Bool ?? true } set { defaults.set(newValue, forKey: "docksToBottom") } }
    /// 0 表示一直保留。
    var keepDays: Int { get { defaults.object(forKey: "keepDays") as? Int ?? 30 } set { defaults.set(newValue, forKey: "keepDays") } }
    /// 图片最多占几个 GB，0 表示不限。
    var pictureLimit: Int { get { defaults.object(forKey: "pictureLimit") as? Int ?? 2 } set { defaults.set(newValue, forKey: "pictureLimit") } }
    /// 最后一次确认收过截图的时间，重启后从这里接着补。
    var screenshotsSeen: Date? { get { defaults.object(forKey: "screenshotsSeen") as? Date } set { defaults.set(newValue, forKey: "screenshotsSeen") } }
    /// 截完直接收，不让系统的缩略图在右下角停着。
    var takesOverScreenshots: Bool { get { defaults.object(forKey: "takesOverScreenshots") as? Bool ?? true } set { defaults.set(newValue, forKey: "takesOverScreenshots") } }
    var copiesScreenshots: Bool { get { defaults.object(forKey: "copiesScreenshots") as? Bool ?? true } set { defaults.set(newValue, forKey: "copiesScreenshots") } }
    /// 系统缩略图被我们关掉之前的样子："absent" 或 "true"。没有值表示我们没动过它。
    var thumbnailBefore: String? { get { defaults.string(forKey: "thumbnailBefore") } set { defaults.set(newValue, forKey: "thumbnailBefore") } }
    var guidesTaken: Int { get { defaults.integer(forKey: "guidesTaken") } set { defaults.set(newValue, forKey: "guidesTaken") } }
    var ignoredApps: [String] {
        get { defaults.stringArray(forKey: "ignoredApps") ?? ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.bitwarden.desktop"] }
        set { defaults.set(newValue, forKey: "ignoredApps") }
    }
    var shortcut: Shortcut {
        get { defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "shortcut") }
    }
}

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var command = false, shift = false, option = false, control = false

    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_V), command: true, shift: true)

    var carbonModifiers: UInt32 {
        (command ? UInt32(cmdKey) : 0) | (shift ? UInt32(shiftKey) : 0) | (option ? UInt32(optionKey) : 0) | (control ? UInt32(controlKey) : 0)
    }

    init(keyCode: UInt32, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.keyCode = keyCode
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// 至少要有 ⌘、⌥、⌃ 之一，否则会吃掉正常打字。
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        self.init(keyCode: UInt32(event.keyCode), command: flags.contains(.command), shift: flags.contains(.shift), option: flags.contains(.option), control: flags.contains(.control))
        guard command || option || control else { return nil }
    }

    var label: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + KeyLayout.name(of: keyCode)
    }
}

enum KeyLayout {
    /// 当前键盘布局下某个键打出的字符。
    static func character(for keyCode: UInt32, command: Bool = false) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0, units = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(keyCode), UInt16(kUCKeyActionDisplay), command ? UInt32(cmdKey >> 8) & 0xFF : 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &units)
        }
        return status == noErr && length > 0 ? String(utf16CodeUnits: units, count: length) : nil
    }

    static func name(of keyCode: UInt32) -> String {
        let special: [Int: String] = [kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        return special[Int(keyCode)] ?? character(for: keyCode)?.uppercased() ?? "?"
    }

    /// Dvorak 等布局里 V 不在老地方；“Dvorak - Qwerty ⌘”按住 ⌘ 又会换回来，所以要带着 ⌘ 查。
    static var keyCodeForV: CGKeyCode { CGKeyCode((0..<UInt32(50)).first { character(for: $0, command: true)?.lowercased() == "v" } ?? UInt32(kVK_ANSI_V)) }
}

/// 全局热键。这套接口不需要任何权限。
@MainActor
final class HotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?

    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        unregister()
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
                let me = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
                MainActor.assumeIsolated { me.onPress?() }
                return noErr
            }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let id = EventHotKeyID(signature: 0x434A_4B59, id: 1)
        return RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, id, GetEventDispatcherTarget(), 0, &reference) == noErr
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }
}

/// 截图后停在右下角的那张系统缩略图。它停着的五秒多里文件还没落盘，谁都拿不到，所以要“一截就收”只能让它不停。
/// 改的是 ⇧⌘5“选项”里的“显示浮动缩览图”，只在夕拾开着时改，退出就还原。
@MainActor
struct SystemThumbnail {
    let preferences: Preferences
    var domain = "com.apple.screencapture" as CFString
    private static let key = "show-thumbnail" as CFString

    private var value: Bool? {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(Self.key, domain) as? Bool
    }

    private func write(_ value: Bool?) {
        CFPreferencesSetAppValue(Self.key, value.map { $0 as CFBoolean }, domain)
        CFPreferencesAppSynchronize(domain)
    }

    func hide() {
        let now = value
        // 用户自己本来就关着，不归我们管，退出时也不该替他打开。
        guard now != false else { return }
        preferences.thumbnailBefore = now == nil ? "absent" : "true"
        write(false)
    }

    func restore() {
        guard let before = preferences.thumbnailBefore else { return }
        preferences.thumbnailBefore = nil
        if value == false { write(before == "true" ? true : nil) }
    }

    /// 我们关掉之后，用户又在 ⇧⌘5 里把它打开了：听用户的。
    var wasTakenBack: Bool { preferences.thumbnailBefore != nil && value != false }
}

/// 盯着剪贴板。系统没有变化通知，只能看计数。
@MainActor
final class PasteboardMonitor {
    enum State { case running, paused, blocked }

    private let pasteboard: NSPasteboard
    private let preferences: Preferences
    private var timer: Timer?
    private var lastCount: Int
    var onCapture: ((Capture) -> Void)?
    var onState: ((State) -> Void)?
    private(set) var state = State.paused { didSet { if state != oldValue { onState?(state) } } }

    init(pasteboard: NSPasteboard, preferences: Preferences) {
        self.pasteboard = pasteboard
        self.preferences = preferences
        lastCount = pasteboard.changeCount
    }

    func start() {
        lastCount = pasteboard.changeCount
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer.tolerance = 0.06
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        state = .running
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        state = .paused
    }

    /// 已看到、等着确认写完的那一次。
    private var pending: (count: Int, app: NSRunningApplication?)?

    private func check() {
        let count = pasteboard.changeCount
        guard count != lastCount else { return }
        // 计数只在清空时加一，随后写内容、补“这是密码”的标记都不再变。
        // 所以先记下来源，隔一小会儿再读，免得读到空的，或赶在密码标记之前把它存下来。
        guard let seen = pending, seen.count == count else {
            pending = (count, NSWorkspace.shared.frontmostApplication)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in if self?.timer != nil { self?.check() } }
            return
        }
        // 系统要求逐次询问或已拒绝时，不去碰它，免得弹窗卡住整个应用。
        switch pasteboard.accessBehavior {
        case .ask, .alwaysDeny: state = .blocked; return
        default: state = .running
        }
        // 清空了还没写：下一轮再看。
        guard !(pasteboard.types ?? []).isEmpty else { return }
        pending = nil
        lastCount = count
        if let id = seen.app?.bundleIdentifier, preferences.ignoredApps.contains(id) { return }
        let source = PasteboardReader.Source(id: seen.app?.bundleIdentifier, name: seen.app?.localizedName ?? "")
        guard let capture = PasteboardReader().read(pasteboard, source: source) else { return }
        // 读的过程中又变了，或刚补上标记，就不要这一份。
        guard pasteboard.changeCount == count, !PasteboardReader.shouldSkip(types: (pasteboard.types ?? []).map(\.rawValue)) else { return }
        onCapture?(capture)
    }
}

/// 写剪贴板；用户开了“直接粘贴”并且给了权限时，再替他按一下 ⌘V。
@MainActor
final class Paster {
    let pasteboard: NSPasteboard
    private let preferences: Preferences

    init(pasteboard: NSPasteboard, preferences: Preferences) {
        self.pasteboard = pasteboard
        self.preferences = preferences
    }

    /// 27.3 起按目标应用授权。旧接口只要放行过任意一个应用就返回真，不能信。
    static func isAllowed(for bundleID: String, prompt: Bool = false) -> Bool {
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
        // 这个常量 27.3 的 SDK 才有，运行时去取，旧系统上取不到就用旧接口。
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "kAXTrustedCheckOptionTargetBundleIdentifier") {
            options[symbol.assumingMemoryBound(to: CFString.self).pointee as String] = bundleID
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func pasteIfAllowed() {
        guard preferences.pastesDirectly, pasteboard.name == .general, let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              !IsSecureEventInputEnabled(), Self.isAllowed(for: id) else { return }
        let pid = app.processIdentifier, key = KeyLayout.keyCodeForV
        // 等焦点回到原来的窗口。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
                event?.flags = .maskCommand
                event?.postToPid(pid)
            }
        }
    }
}
