import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let arguments = Arguments(CommandLine.arguments)
if let demo = arguments.demo {
    Demo.run(demo)
} else {
    // --isolated 目录：走完整的真实流程，但用自己的历史、偏好和剪贴板，给测试用。
    // 再加 --takes-over 才会动系统截图的选项，见 scripts/shottest.sh。
    let delegate = arguments.isolated.map { folder in
        AppDelegate(directory: folder, pasteboard: NSPasteboard(name: .init("xishi-isolated")), preferences: Preferences(defaults: UserDefaults(suiteName: "app.xishi.isolated")!), takesOver: arguments.takesOver)
    } ?? AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
