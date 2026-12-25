import AppKit
import ScrollCore
import SwiftUI

struct Arguments {
    struct Demo {
        var fixtures: URL
        var content = "mixed", scene = "row", output: URL?, dark = false, floats = false, tide = false, quiet = false, screen = CGSize(width: 1_470, height: 956), repeats = 1
    }

    var demo: Demo?
    var isolated: URL?
    var takesOver = false

    init(_ list: [String]) {
        func value(_ name: String) -> String? { list.firstIndex(of: name).flatMap { $0 + 1 < list.count ? list[$0 + 1] : nil } }
        isolated = value("--isolated").map { URL(filePath: $0) }
        takesOver = list.contains("--takes-over")
        guard let folder = value("--demo") else { return }
        var demo = Demo(fixtures: URL(filePath: folder))
        demo.content = value("--content") ?? demo.content
        demo.scene = value("--scene") ?? demo.scene
        demo.output = value("--output").map { URL(filePath: $0) }
        demo.dark = list.contains("--dark")
        demo.tide = list.contains("--tide")
        demo.quiet = list.contains("--quiet")
        demo.floats = list.contains("--floats")
        demo.repeats = value("--repeat").flatMap(Int.init) ?? 1
        if let size = value("--screen")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 { demo.screen = CGSize(width: size[0], height: size[1]) }
        self.demo = demo
    }
}

/// 用合成内容演示和出图。自己的临时目录、自己命名的剪贴板，不记录、不联网、不碰真实历史。
@MainActor
enum Demo {
    struct Item: Decodable {
        var type: String
        var text: String? = nil, title: String? = nil, src: String? = nil, kind: String? = nil
        var app: String, ago: String
        var ocr: String? = nil
    }

    static let bundleIDs = ["Safari": "com.apple.Safari", "备忘录": "com.apple.Notes", "终端": "com.apple.Terminal", "Xcode": "com.apple.dt.Xcode", "地图": "com.apple.Maps", "照片": "com.apple.Photos",
                            "信息": "com.apple.MobileSMS", "邮件": "com.apple.mail", "访达": "com.apple.finder", "通讯录": "com.apple.AddressBook", "系统设置": "com.apple.systempreferences", "文稿": "com.apple.TextEdit",
                            "微信": "com.apple.FaceTime", "Figma": "com.apple.freeform", "Chrome": "com.apple.Safari", "TablePlus": "com.apple.shortcuts", "iPhone 镜像": "com.apple.ScreenContinuity"]

    /// 几种长宽的截图落下后的样子，排在一张图里看。
    private static func renderLanding(_ demo: Arguments.Demo) throws {
        let images = ((try? FileManager.default.subpathsOfDirectory(atPath: demo.fixtures.path)) ?? []).filter { $0.hasSuffix(".png") }.sorted().prefix(4).map { demo.fixtures.appending(path: $0) }
        let cards = images.compactMap { Landing.Picture(url: $0, rect: nil) }.enumerated().map { index, picture in
            let points = CGSize(width: picture.image.width / 2, height: picture.image.height / 2)
            return (picture, Landing.size(for: index == 3 ? CGSize(width: 40, height: 12) : points))
        }
        let size = CGSize(width: 1_000, height: 220)
        guard let context = CGContext(data: nil, width: 2_000, height: 440, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(CGColor(red: 0.42, green: 0.5, blue: 0.58, alpha: 1))
        context.fill(CGRect(origin: .zero, size: CGSize(width: 500, height: 220)))
        context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.94, alpha: 1))
        context.fill(CGRect(x: 500, y: 0, width: 500, height: 220))
        for (index, (picture, area)) in cards.enumerated() {
            let card = LandedCard(frame: CGRect(origin: .zero, size: CGSize(width: 250, height: size.height)))
            card.fill(picture, note: "已拷贝", scale: 2)
            card.lay(CGRect(x: ((250 - area.width) / 2).rounded(), y: 48, width: area.width, height: area.height))
            card.showNote()
            context.saveGState()
            context.translateBy(x: CGFloat(index) * 250, y: 0)
            card.layer?.render(in: context)
            context.restoreGState()
        }
        guard let output = demo.output, let image = context.makeImage(), let file = CGImageDestinationCreateWithURL(output as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }

    static func run(_ demo: Arguments.Demo) {
        NSApp.setActivationPolicy(demo.scene == "selftest" ? .accessory : .prohibited)
        NSApp.appearance = NSAppearance(named: demo.dark ? .darkAqua : .aqua)
        Task {
            do {
                if demo.scene == "performance" { exit(try await SelfTest.performance(demo) ? 0 : 1) }
                if demo.scene == "selftest" { exit(try await (demo.tide ? SelfTest.runTide(demo) : SelfTest.run(demo)) ? 0 : 1) }
                if demo.scene == "landing" { try renderLanding(demo); exit(0) }
                if demo.tide, demo.scene != "selftest" { try await renderTide(demo); exit(0) }
                if ["welcome", "settings"].contains(demo.scene) { try await renderWindow(demo) } else { try await render(demo) }
            } catch { FileHandle.standardError.write(Data("演示失败：\(error)\n".utf8)); exit(1) }
            exit(0)
        }
        NSApp.run()
    }

    static func library(_ demo: Arguments.Demo) async throws -> Library {
        let directory = FileManager.default.temporaryDirectory.appending(path: "xishi-demo-\(UUID().uuidString)")
        let library = Library(store: try ClipStore(directory: directory))
        library.recognizesText = false
        for capture in try captures(demo).reversed() { await library.add(capture, announce: false) }
        if demo.content == "guide" { library.guides = Guide.clips(shortcut: "⇧⌘V") }
        if demo.content == "pins" {
            // 最旧的那几件固定起来。
            for clip in (try await library.store.clips()).suffix(5).reversed() { try await library.store.setPinned(clip.createdAt, for: clip.id) }
        }
        await library.start()
        return library
    }

    static func captures(_ demo: Arguments.Demo) throws -> [Capture] {
        let now = Date.now
        func load(_ name: String) throws -> [Item] { try JSONDecoder().decode([Item].self, from: Data(contentsOf: demo.fixtures.appending(path: name))) }
        var items: [Item]
        switch demo.content {
        case "text": items = try load("items-text-day.json")
        case "pins":
            items = try load("items-text-day.json") + ["开户行：招商银行上海长宁支行", "studio@example.com", "上海市长宁区长宁路 1018 号 3 楼", "您好，附件是这个月的对账单，麻烦核对一下，有问题随时联系我。", "021-6437 8890"].enumerated().map { Item(type: "text", text: $0.element + "", app: ["备忘录", "邮件", "地图", "邮件", "通讯录"][$0.offset], ago: "\($0.offset + 30) 小时前") }
        case "chat":
            items = ["好的", "从这个路口进去，左手第二个门", "收到！", "周六那家店的地址你还有吗", "好，顺便把停车的位置也发我，上回绕了两圈才找到入口", "上海市长宁区长宁路 1018 号 3 楼", "谢谢！", "13:40 到", "那就周四下午三点", "好的好的"].enumerated().map {
                Item(type: "text", text: $0.element, app: "微信", ago: "\($0.offset * 4 + 1) 分钟前")
            }
        case "shots":
            let names = ["shot-dashboard.png", "shot-settings.png", "shot-region.png", "similar-1.png", "similar-2.png", "similar-3.png", "similar-4.png", "shot-map.png", "shot-chat.png", "shot-long.png", "shot-editor.png", "similar-6.png"]
            let titles = ["similar-1.png": "通知", "similar-2.png": "声音", "similar-3.png": "专注模式", "similar-4.png": "显示器"]
            items = names.enumerated().map { Item(type: "image", src: "img/" + $0.element, kind: "screenshot", app: "截图", ago: "\($0.element.hasPrefix("similar") ? 20 + $0.offset : $0.offset * 9 + 1) 分钟前", ocr: titles[$0.element]) }
        case "empty", "guide": items = []
        case "files":
            let folder = demo.fixtures.appending(path: "img"), one = ["photo-ridge.jpg", "观众须知.pdf", "shot-map.png"]
            items = one.enumerated().map { Item(type: "file", text: folder.appending(path: $0.element).path, app: "访达", ago: "\($0.offset * 3 + 1) 分钟前") }
            items += [Item(type: "file", text: folder.path, app: "访达", ago: "12 分钟前"), Item(type: "file", text: one.map { folder.appending(path: $0).path }.joined(separator: "\n"), app: "访达", ago: "14 分钟前"),
                      Item(type: "text", text: "open /Users/demo/Documents/project/explore/feel/round3/index.html", app: "终端", ago: "20 分钟前"), Item(type: "text", text: "git push", app: "终端", ago: "22 分钟前"),
                      Item(type: "text", text: "/Users/demo/Library/Application Support/Notes/archive.sqlite", app: "终端", ago: "25 分钟前"),
                      Item(type: "link", text: "https://github.com/example/OrbDock", app: "Safari", ago: "30 分钟前"), Item(type: "link", text: "https://www.apple.com/", app: "Safari", ago: "31 分钟前"),
                      Item(type: "text", text: "我想重新设计打字体验，从头想，不是接着改。这一轮只定方向，不改 LumaIME 的代码。\n\n【我的感受】\n- 我每天主要在这些地方打字：【例：聊天、写文档】\n- 最烦的是候选词跳来跳去", app: "备忘录", ago: "40 分钟前"),
                      Item(type: "color", text: "#E9A15B", app: "Figma", ago: "50 分钟前")]
        case "dirty":
            let long = String(repeating: "这是一段很长的会议记录，里面有许多没有整理过的句子。", count: 240)
            items = [Item(type: "text", text: long, app: "备忘录", ago: "刚刚"), Item(type: "text", text: "SF1392847561029", app: "微信", ago: "2 分钟前"),
                     Item(type: "link", text: "https://example.com/very/long/path/that/keeps/going/and/going?utm_source=newsletter&utm_medium=email&token=8f3a9c1b2d4e", app: "Safari", ago: "3 分钟前"),
                     Item(type: "text", text: "姓名\t电话\t地址\n陈默\t021-6437 8890\t长宁路\n林一\t021-6437 8891\t愚园路\n张伟\t021-6437 8892\t武康路", app: "访达", ago: "4 分钟前"),
                     Item(type: "text", text: "🎉🎉🎉", app: "信息", ago: "5 分钟前"), Item(type: "text", text: "。", app: "信息", ago: "6 分钟前"),
                     Item(type: "text", text: "/Users/demo/Library/Developer/Xcode/DerivedData/build-29af/Products/Release/scroll.app/Contents/MacOS/scroll", app: "终端", ago: "7 分钟前"),
                     Item(type: "color", text: "#13303A", app: "Figma", ago: "8 分钟前"), Item(type: "color", text: "#FFFFFF", app: "Figma", ago: "9 分钟前"),
                     Item(type: "text", text: "Donaudampfschifffahrtsgesellschaftskapitän", app: "Safari", ago: "10 分钟前"), Item(type: "file", text: "照片存档", app: "访达", ago: "11 分钟前"),
                     Item(type: "code", text: "x = 1\ny = 2", app: "Xcode", ago: "12 分钟前")]
        default: items = try load("items.json")
        }
        var result: [Capture] = []
        for round in 0..<demo.repeats {
            for item in items {
                let age = seconds(item.ago, now: now) + Double(round) * 86_400
                var clip = Clip(kind: .text, title: item.title, appID: item.app == "截图" ? "com.apple.screencaptureui" : bundleIDs[item.app], appName: item.app, createdAt: now.addingTimeInterval(-age), recognizedText: item.ocr)
                if let source = item.src {
                    var data = try Data(contentsOf: demo.fixtures.appending(path: source))
                    clip.kind = .image
                    clip.pixelSize = ImageFile.pixelSize(of: data)
                    clip.isScreenshot = item.kind?.contains("screenshot") == true
                    if clip.isScreenshot, let size = clip.pixelSize { clip.screenRect = CGRect(x: 236, y: 96, width: size.width / 2, height: size.height / 2) }
                    if round > 0 { data.append(UInt8(truncatingIfNeeded: round)) }
                    result.append(Capture(clip: clip, payloads: [], image: .init(data: data, fileExtension: URL(filePath: source).pathExtension)))
                } else {
                    let text = (item.text ?? "") + (round > 0 ? "\(round)" : "")
                    clip.kind = Clip.Kind(rawValue: item.type) ?? Classifier.kind(of: text)
                    clip.text = text
                    clip.characterCount = text.count
                    if clip.kind == .file, text.hasPrefix("/") {
                        let urls = text.split(separator: "\n").map { URL(filePath: String($0)) }
                        clip.text = urls.map(\.lastPathComponent).joined(separator: "\n")
                        clip.title = urls[0].deletingLastPathComponent().path
                        clip.characterCount = urls.count
                        result.append(Capture(clip: clip, payloads: urls.enumerated().map { Payload(item: $0.offset, type: "public.file-url", data: Data($0.element.absoluteString.utf8)) }))
                        continue
                    }
                    result.append(Capture(clip: clip, payloads: [Payload(type: "public.utf8-plain-text", data: Data(text.utf8))]))
                }
            }
        }
        return result
    }

    private static func seconds(_ ago: String, now: Date) -> TimeInterval {
        let number = Double(ago.filter(\.isNumber)) ?? 0
        if ago.hasSuffix("分钟前") { return number * 60 }
        if ago.hasSuffix("小时前") { return number * 3_600 }
        if let match = ago.firstMatch(of: /昨天 (\d+):(\d+)/), let hour = Int(match.1), let minute = Int(match.2) {
            let calendar = Calendar.current, yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
            return now.timeIntervalSince(calendar.date(bySettingHour: hour, minute: minute, second: 0, of: yesterday)!)
        }
        return 5
    }

    // MARK: 出图

    private static func renderWindow(_ demo: Arguments.Demo) async throws {
        let model = SettingsModel()
        model.screenshotFolder = URL(filePath: "/Users/demo/Desktop")
        model.ignoredApps = ["com.apple.Passwords"]
        model.launchesAtLogin = demo.scene == "welcome"
        model.pictureBytes = 48_300_000
        let view = demo.scene == "welcome" ? AnyView(WelcomeView(model: model)) : AnyView(SettingsView(model: model))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        try await Task.sleep(for: .milliseconds(400))
        guard let output = demo.output, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: output)
    }

    /// Tide 离屏出图，玻璃是系统的真玻璃。
    static func renderTide(_ demo: Arguments.Demo) async throws {
        let library = try await library(demo), surface = TideSurface(library: library)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: demo.screen), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = surface
        await library.preload(library.clips)
        library.onChange = { surface.rebuild(arrived: $0); surface.setCount(library.query.isEmpty ? "" : library.clips.isEmpty ? "没有" : "\(library.clips.count) 件") }
        library.onImage = { surface.pictureReady($0) }
        surface.prepare(size: demo.screen, scale: 2)
        let parts = demo.scene.split(separator: ":").map(String.init)
        if demo.content == "files" { try await Task.sleep(for: .milliseconds(1_800)) }
        if parts.count > 1, let index = Int(parts[1]) { surface.pick(index) }
        surface.showsNumbers = demo.scene.hasSuffix("#")
        if parts[0] == "piece" { surface.go(to: .piece) }
        if parts[0] == "search" {
            surface.field.stringValue = parts.count > 1 ? parts[1] : "上"
            surface.queryChanged(surface.field.stringValue, composing: false)
            try await Task.sleep(for: .milliseconds(150))
        }
        if parts[0] == "wave" { surface.finishMotion(); surface.pick(Int(parts[2]) ?? 6); for _ in 0..<(parts.count > 3 ? Int(parts[3]) ?? 7 : 7) { surface.advance(1 / 60) }; surface.paint() } else { surface.finishMotion() }
        try await Task.sleep(for: .milliseconds(parts[0] == "piece" ? 450 : 40))
        if parts[0] != "wave" { surface.finishMotion() }
        guard let output = demo.output else { return }
        let desktop = ImageFile.thumbnail(of: demo.fixtures.appending(path: demo.content == "plain" ? "img/similar-1.png" : "img/desktop.png"), longEdge: 2_940)
        if let image = try GlassCamera.shoot(surface, in: window, over: desktop, size: demo.screen) { try ImageFile.png(image)?.write(to: output) }
    }

    static func render(_ demo: Arguments.Demo) async throws {
        let library = try await library(demo), board = Board(library: library)
        board.docksToBottom = !demo.floats
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: demo.screen), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = board
        await library.preload(library.clips)
        library.onChange = { board.rebuild(arrived: $0); board.setCount(library.query.isEmpty ? "" : library.clips.isEmpty ? "没有" : "\(library.clips.count) 件") }
        board.prepare(size: demo.screen, scale: 2)

        func settle() { for _ in 0..<400 where board.advance(1 / 60) {}; board.paint() }
        let parts = demo.scene.split(separator: ":").map(String.init)
        if parts.count > 1, let index = Int(parts[1]) { board.select(index); settle() }
        switch parts[0] {
        case "day": board.go(to: .day)
        case "piece": board.go(to: .piece)
        case "search":
            board.head.field.stringValue = parts.count > 1 ? parts[1] : "上"
            board.queryChanged(board.head.field.stringValue, composing: false)
            try await Task.sleep(for: .milliseconds(200))
            board.rebuild(arrived: nil)
        case "zoom": // zoom:选中:百分比，看中间帧
            board.go(to: .day)
            let progress = Double(parts[2]) ?? 50
            board.freeze(zoom: 1 - progress / 100)
        default: break
        }
        if parts[0] != "zoom" { settle() }
        try await Task.sleep(for: .milliseconds(parts[0] == "piece" ? 500 : 60))
        if parts[0] != "zoom" { settle() }

        try composite(board, window: window, demo: demo)
    }

    private static func composite(_ view: NSView, window: NSWindow, demo: Arguments.Demo) throws {
        guard let output = demo.output else { return }
        let scale = 2.0, size = CGSize(width: demo.screen.width * scale, height: demo.screen.height * scale)
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if let desk = ImageFile.thumbnail(of: demo.fixtures.appending(path: "img/desktop.png"), longEdge: 2_940) { context.draw(desk, in: CGRect(origin: .zero, size: size)) }
        window.displayIfNeeded()
        context.scaleBy(x: scale, y: scale)
        // 根视图是翻转坐标，离屏渲染时要自己翻回来。
        context.translateBy(x: 0, y: demo.screen.height)
        context.scaleBy(x: 1, y: -1)
        CATransaction.flush()
        view.layer?.render(in: context)
        try ImageFile.png(context.makeImage()!)?.write(to: output)
    }
}
