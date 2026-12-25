import AppKit
import ScrollCore
import SwiftUI

@MainActor @Observable
final class SettingsModel {
    enum Change {
        case shortcut(Shortcut), recording(Bool), screenshots(Bool), takesOverScreenshots(Bool), copiesScreenshots(Bool), pastesDirectly(Bool), askForPasting(String), recognizesText(Bool), keepDays(Int), pictureLimit(Int), ignored([String]), launchesAtLogin(Bool), docksToBottom(Bool), skin(Skin), clear, start
    }

    var shortcut = Shortcut.standard
    var shortcutProblem: String?
    var collectsScreenshots = true
    var takesOverScreenshots = true
    var copiesScreenshots = true
    var screenshotFolder: URL?
    var screenshotProblem: String?
    var pastesDirectly = false
    var recognizesText = true
    var keepDays = 30
    var pictureLimit = 2
    /// 图片现在占了多少，打开设置时量一次。
    var pictureBytes = 0
    var docksToBottom = true
    var skin = Skin.tide
    var ignoredApps: [String] = []
    var launchesAtLogin = false
    @ObservationIgnored var apply: (Change) -> Void = { _ in }

    func load(_ preferences: Preferences) {
        shortcut = preferences.shortcut
        collectsScreenshots = preferences.hasStarted ? preferences.collectsScreenshots : true
        takesOverScreenshots = preferences.takesOverScreenshots
        copiesScreenshots = preferences.copiesScreenshots
        pastesDirectly = preferences.pastesDirectly
        recognizesText = preferences.recognizesText
        keepDays = preferences.keepDays
        pictureLimit = preferences.pictureLimit
        docksToBottom = preferences.docksToBottom
        skin = preferences.skin
        ignoredApps = preferences.ignoredApps
    }

    func binding<T>(_ path: ReferenceWritableKeyPath<SettingsModel, T>, _ change: @escaping (T) -> Change) -> Binding<T> {
        Binding { self[keyPath: path] } set: { self[keyPath: path] = $0; self.apply(change($0)) }
    }
}

struct SettingsView: View {
    @Bindable var model: SettingsModel
    @State private var confirmsClearing = false

    var body: some View {
        Form {
            Section {
                LabeledContent("展开") { ShortcutRecorder(model: model) }
                if let problem = model.shortcutProblem { Text(problem).foregroundStyle(.red) }
                Picker("主题", selection: model.binding(\.skin) { .skin($0) }) {
                    ForEach(Skin.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if model.skin == .scroll { Picker("位置", selection: model.binding(\.docksToBottom) { .docksToBottom($0) }) {
                    Text("贴着屏幕底部").tag(true)
                    Text("悬浮在中下").tag(false)
                } }
                Toggle(isOn: model.binding(\.launchesAtLogin) { .launchesAtLogin($0) }) {
                    Text("登录时打开")
                    if !model.launchesAtLogin { Text("关着的话，重启后要自己打开，在那之前复制的都不会记下。") }
                }
            }
            Section("截图") {
                Toggle(isOn: model.binding(\.collectsScreenshots) { .screenshots($0) }) {
                    Text("收进系统截图")
                    if let folder = model.screenshotFolder { Text("用 ⇧⌘3、⇧⌘4、⇧⌘5 截下、存在“\(FileManager.default.displayName(atPath: folder.path))”里的图。原文件不动。") }
                }
                if let problem = model.screenshotProblem { Text(problem).foregroundStyle(.red) }
                if model.collectsScreenshots {
                    Toggle(isOn: model.binding(\.takesOverScreenshots) { .takesOverScreenshots($0) }) {
                        Text("一截就收")
                        Text("截完不在右下角停留，直接收进夕拾，在屏幕底边露一下。关掉这项或退出夕拾，系统的浮动缩览图就会回来。")
                    }
                    Toggle(isOn: model.binding(\.copiesScreenshots) { .copiesScreenshots($0) }) {
                        Text("截完自动拷贝")
                        Text("马上就能按 ⌘V 贴出去。")
                    }
                }
                Toggle(isOn: model.binding(\.recognizesText) { .recognizesText($0) }) {
                    Text("识别图中文字")
                    Text("这样能搜到图里的字。只在这台 Mac 上进行。")
                }
            }
            Section("粘贴") {
                Toggle(isOn: model.binding(\.pastesDirectly) { .pastesDirectly($0) }) {
                    Text("回车后直接粘贴")
                    Text("关着的时候，回车只是拷贝，由你按 ⌘V。打开后，需要在系统设置里允许夕拾控制你要粘贴到的 App。选“选取 App”逐个允许就够，不必整机放行。")
                }
                if model.pastesDirectly { PastePermission(model: model) }
            }
            Section("记录") {
                Picker(selection: model.binding(\.keepDays) { .keepDays($0) }) {
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                    Text("一年").tag(365)
                    Text("一直").tag(0)
                } label: {
                    Text("保留")
                    Text("按 ⌘P 固定的常用内容一直留着，不算在内。")
                }
                Picker(selection: model.binding(\.pictureLimit) { .pictureLimit($0) }) {
                    ForEach([1, 2, 5, 10], id: \.self) { Text("\($0) GB").tag($0) }
                    Text("不限").tag(0)
                } label: {
                    Text("图片最多占")
                    Text("现在用了 \(model.pictureBytes.formatted(.byteCount(style: .file)))。满了从最旧的图片清起，文字不动。")
                }
                IgnoredApps(model: model)
                Button("清空所有记录…", role: .destructive) { confirmsClearing = true }
                    .confirmationDialog("清空所有记录？", isPresented: $confirmsClearing) {
                        Button("清空", role: .destructive) { model.apply(.clear) }
                    } message: { Text("会从磁盘上抹掉，不能恢复。固定的常用内容也一起清掉。") }
            }
            Section {
                LabeledContent {
                    Button("查看最新版本") { NSWorkspace.shared.open(Release.page) }
                } label: {
                    Text("夕拾 \(Release.version)")
                    Text("在浏览器里打开下载页。夕拾自己不联网，所以有新版也不会主动提醒。")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 620)
    }
}

private struct IgnoredApps: View {
    @Bindable var model: SettingsModel

    var body: some View {
        DisclosureGroup("不记录这些 App") {
            ForEach(model.ignoredApps, id: \.self) { id in
                LabeledContent(name(of: id)) {
                    Button("移除", systemImage: "minus.circle") { change(model.ignoredApps.filter { $0 != id }) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Button("添加…") { pick() }
        }
    }

    private func name(of id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }

    private func change(_ list: [String]) {
        model.ignoredApps = list
        model.apply(.ignored(list))
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier, !model.ignoredApps.contains(id) else { return }
        change(model.ignoredApps + [id])
    }
}

/// 逐个 App 请求权限，不把人推去整机放行。
private struct PastePermission: View {
    @Bindable var model: SettingsModel
    @State private var picked: String?
    @State private var tick = 0

    private var apps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }.sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    var body: some View {
        ForEach(apps, id: \.processIdentifier) { app in
            let id = app.bundleIdentifier ?? "", allowed = tick >= 0 && Paster.isAllowed(for: id)
            LabeledContent {
                if allowed { Text("已允许").foregroundStyle(.secondary) } else { Button("请求允许") { model.apply(.askForPasting(id)) } }
            } label: { Text(app.localizedName ?? id) }
        }
        .task {
            // 授权在系统设置里完成，回来后要自己看一眼。
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(2)); tick += 1 }
        }
    }
}

struct ShortcutRecorder: View {
    @Bindable var model: SettingsModel
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? "按下新的组合" : model.shortcut.label) { isRecording ? stop() : start() }
            .monospacedDigit()
            .onDisappear(perform: stop)
            .accessibilityLabel("展开的快捷键，\(model.shortcut.label)")
    }

    private func start() {
        isRecording = true
        model.apply(.recording(true))
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            guard let shortcut = Shortcut(event: event) else { NSSound.beep(); return nil }
            model.shortcut = shortcut
            stop()
            model.apply(.shortcut(shortcut))
            return nil
        }
    }

    private func stop() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        model.apply(.recording(false))
    }
}

/// 第一次打开。只问两件事，点“开始”之前什么都不记录。
/// 第一次打开。左边说这是什么，右边把要替用户做的事一件件摆出来，点“开始”才算数。
struct WelcomeView: View {
    @Bindable var model: SettingsModel

    /// 和图标同一片天色：上面是夜，下面是还没落完的日光。
    private static let sky = LinearGradient(stops: [.init(color: Color(red: 0.09, green: 0.16, blue: 0.26), location: 0), .init(color: Color(red: 0.24, green: 0.33, blue: 0.45), location: 0.42),
                                                    .init(color: Color(red: 0.72, green: 0.53, blue: 0.46), location: 0.8), .init(color: Color(red: 0.93, green: 0.70, blue: 0.49), location: 1)], startPoint: .top, endPoint: .bottom)

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84).padding(.leading, -8).accessibilityHidden(true)
                Spacer()
                Text("夕拾").font(.custom("STSongti-SC-Regular", size: 52))
                // 断成两行：系统排宋体时，行中的逗号后面会多出半个字的空。
                Text("复制过的，\n都在这里。").font(.custom("STSongti-SC-Regular", size: 18)).lineSpacing(5).opacity(0.92).padding(.top, 10)
            }
            .foregroundStyle(.white)
            .padding(EdgeInsets(top: 44, leading: 36, bottom: 40, trailing: 24))
            .frame(width: 270, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(Self.sky)

            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("展开").fontWeight(.medium)
                        Text("在哪个 App 里都能按。点一下可以换。").foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShortcutRecorder(model: model).controlSize(.large)
                }
                choice("接管系统截图", model.screenshotFolder.map { "⇧⌘4 截完直接收下并拷贝，不在右下角停留。图照旧存在“\(FileManager.default.displayName(atPath: $0.path))”，系统可能会问你一次。" } ?? "", $model.collectsScreenshots)
                choice("登录时打开", "重启后接着记，不用自己去开。", $model.launchesAtLogin)
                Spacer(minLength: 0)
                HStack(alignment: .center, spacing: 16) {
                    Label("只存在这台 Mac 上，不联网。密码管理器里的内容不会记。", systemImage: "lock.fill")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        model.apply(.screenshots(model.collectsScreenshots))
                        model.apply(.launchesAtLogin(model.launchesAtLogin))
                        model.apply(.start)
                    } label: { Text("开始").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 18).padding(.vertical, 3) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).keyboardShortcut(.defaultAction)
                }
            }
            .font(.system(size: 13))
            .padding(EdgeInsets(top: 48, leading: 34, bottom: 34, trailing: 34))
            .frame(width: 430)
        }
        .frame(height: 400)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
    }

    private func choice(_ title: String, _ detail: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 20)
            }
        }
        .toggleStyle(.switch)
    }
}
