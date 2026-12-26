import AppKit
import ScrollCore

/// 真的打开面板，在进程内走一遍主要操作。用合成内容和私有剪贴板；不向系统发按键。
@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        if !ok { failures += 1 }
        log("\(ok ? "通过" : "失败")  \(what)")
    }

    private static var output: URL?
    private static func log(_ line: String) {
        print(line)
        guard let output, let handle = try? FileHandle(forWritingTo: output) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((line + "\n").utf8))
        try? handle.close()
    }

    private static func wait(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    /// 几千条历史：装载、重排、呼出各要多久，占多少内存。
    static func performance(_ demo: Arguments.Demo) async throws -> Bool {
        output = demo.output
        if let output { try Data().write(to: output) }
        let clock = ContinuousClock(), library = try await Demo.library(demo), board = Board(library: library)
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1_470, height: 956), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = board
        while library.clips.count < (try await library.store.count()) { let before = library.clips.count; library.loadMore(); await wait(20); if library.clips.count == before { await wait(60) } }
        let first = clock.measure { board.prepare(size: CGSize(width: 1_470, height: 956), scale: 2) }
        let again = clock.measure { board.prepare(size: CGSize(width: 1_470, height: 956), scale: 2) }
        // 几千条全装载只会出现在面板开着、一路翻到很后面时；这时新来一件会整卷重排一次。
        check(again < .milliseconds(100), "\(library.clips.count) 条全部装载：首次排版 \(first)，之后每次呼出前的准备 \(again)")
        library.trim()
        board.prepare(size: CGSize(width: 1_470, height: 956), scale: 2)
        board.measureScroll(by: 9_000)
        let place = board.scrollTarget
        library.loadMore(); await wait(150)
        check(library.clips.count > 240 && abs(board.scrollTarget - place) < 1, "翻到后面时加载更多，画面不会被拽回开头")
        library.trim()
        let trimmed = clock.measure { board.prepare(size: CGSize(width: 1_470, height: 956), scale: 2) }
        check(trimmed < .milliseconds(16), "收起后只留 \(library.clips.count) 条，再呼出的准备 \(trimmed)")
        library.loadMore(); await wait(100); library.loadMore(); await wait(100)
        let search = await clock.measure { _ = try? await library.store.clips(matching: "长宁 12", limit: 240) }
        check(search < .milliseconds(50), "搜索 \(search)")
        var times: [Double] = []
        for _ in 0..<600 { times.append(Double(clock.measure { board.measureScroll(by: 120) }.components.attoseconds) / 1e15) }
        times.sort()
        check(times[570] < 8.3, String(format: "快速滚动每帧 p50 %.2f / p95 %.2f / p99 %.2f / 最大 %.2f 毫秒", times[300], times[570], times[594], times[599]))
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        log("      内存峰值 \(usage.ru_maxrss / 1_048_576) MB")
        log(failures == 0 ? "全部通过" : "\(failures) 项失败")
        return failures == 0
    }

    /// Tide 的主要操作，外加换主题。
    static func runTide(_ demo: Arguments.Demo) async throws -> Bool {
        output = demo.output
        if let output { try Data().write(to: output) }
        let library = try await Demo.library(demo), pasteboard = NSPasteboard(name: .init("xishi-selftest-\(UUID().uuidString)"))
        let paster = Paster(pasteboard: pasteboard, preferences: Preferences(defaults: UserDefaults(suiteName: "xishi-selftest")!))
        let controller = PanelController(library: library, paster: paster, skin: .tide), tide = controller.board as! TideSurface, field = tide.field
        controller.isQuiet = demo.quiet
        if demo.quiet { log("（静默模式：不显示窗口，焦点和流畅度两类检查跳过）") }
        /// 面板是不是握着键盘。静默模式下没有真的显示，不检查这一条。
        var hasKeyboard: Bool { demo.quiet || controller.panel.isKeyWindow }
        await library.preload(library.clips)
        var editor: NSTextView { field.currentEditor() as! NSTextView }
        func press(_ selector: Selector) { editor.doCommand(by: selector) }
        func command(_ key: String, _ code: UInt16) {
            _ = controller.panel.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: controller.panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        }
        func swipe(_ dx: Int32, phase: Int64 = 0, momentum: Int64 = 0) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase)
            event.setIntegerValueField(CGEventField(rawValue: 123)!, value: momentum)
            event.location = CGPoint(x: 735, y: tide.trayFrame.midY)
            if let event = NSEvent(cgEvent: event) { tide.scrollWheel(with: event) }
        }
        func point(at x: CGFloat, _ y: CGFloat? = nil) {
            let place = tide.convert(CGPoint(x: x, y: y ?? tide.trayFrame.midY), to: nil)
            tide.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        }
        let anywhere = NSRange(location: NSNotFound, length: 0), clock = ContinuousClock(), front = NSWorkspace.shared.frontmostApplication?.processIdentifier

        controller.open(); await wait(300); controller.close(); await wait(260)
        check(!controller.panel.isVisible, "收起后面板真的离开屏幕")
        let opening = clock.measure { controller.open() }
        check(opening < .milliseconds(60), "Tide 呼出耗时 \(opening)")
        await wait(200)
        // 静默测试时用户自己会切换应用，那不算；要紧的是我们没有抢到前台。
        let current = NSWorkspace.shared.frontmostApplication?.processIdentifier, mine = ProcessInfo.processInfo.processIdentifier
        check(hasKeyboard && current != mine && (demo.quiet || current == front), "拿到键盘，没有抢走前台")
        check(tide.selected == 0, "停在最新的一件")

        editor.insertText("上", replacementRange: anywhere); await wait(160)
        check(library.query == "上" && (1..<22).contains(library.clips.count), "直接打字就能搜，找到 \(library.clips.count) 件")
        editor.insertText("绝对没有", replacementRange: anywhere); await wait(140)
        press(#selector(NSResponder.moveDown(_:))); press(#selector(NSResponder.moveRight(_:))); press(#selector(NSResponder.insertNewline(_:)))
        check(controller.isOpen && library.clips.isEmpty, "没有结果时乱按不会出错")
        press(#selector(NSResponder.cancelOperation(_:))); await wait(200)
        check(controller.isOpen && library.query.isEmpty && tide.passageCount > 15, "Esc 先清空搜索")
        editor.setMarkedText("jie tu", selectedRange: NSRange(location: 6, length: 0), replacementRange: anywhere)
        check(field.isComposing && library.query.isEmpty, "组字时还不搜索")
        editor.insertText("截图", replacementRange: editor.markedRange()); await wait(160)
        check(library.query == "截图", "选字后开始搜索")
        press(#selector(NSResponder.cancelOperation(_:))); await wait(200)

        tide.selectEdge(last: false)
        for _ in 0..<5 { press(#selector(NSResponder.moveRight(_:))) }
        check(tide.column(of: tide.selected) == 5, "右键走五列")
        if let pair = tide.pairs.last, tide.column(of: pair[0]) > 0 {
            tide.pick(pair[0])
            press(#selector(NSResponder.moveDown(_:)))
            let down = tide.selected
            press(#selector(NSResponder.moveDown(_:)))
            check(down == pair[1] && tide.selected == pair[1], "叠着的两张：下键到下面那张，到底就停")
            press(#selector(NSResponder.moveLeft(_:))); press(#selector(NSResponder.moveRight(_:)))
            check(tide.selected == pair[1], "往左再往右，回到同一排")
            press(#selector(NSResponder.moveUp(_:)))
            check(tide.selected == pair[0], "上键回到上面那张")
            await wait(500)
            // 从上到下一个点一个点走，只换一次，不来回跳。
            var order: [Int] = []
            let x = tide.restingPoint(of: pair[0]).x
            point(at: x + 6, tide.restingPoint(of: pair[0]).y - 20)
            for y in stride(from: tide.restingPoint(of: pair[0]).y - 16, through: tide.restingPoint(of: pair[1]).y + 30, by: 1) {
                point(at: x, y); tide.advance(1 / 60); tide.paint()
                if order.last != tide.selected { order.append(tide.selected) }
            }
            check(order == pair, "指针从上面那张走到下面那张，只换一次")
            await wait(400)
            check(!tide.shownFrame(of: pair[0]).intersects(tide.shownFrame(of: pair[1])), "浮起时上下两张不会压到一起")
        } else { check(false, "合成内容里应该有叠着的短内容") }

        // 指针：一个点一个点扫过整条玻璃，选中的只能往一个方向走，不许来回跳，内容也不许自己滚。
        tide.selectEdge(last: false); await wait(300); await settled { tide.isAtRest }
        point(at: 60); point(at: 66); await wait(260)
        var order: [Int] = [], outside = 0
        let still = tide.scrollOffset
        for x in stride(from: CGFloat(66), through: tide.trayFrame.maxX - 40, by: 1) {
            point(at: x)
            tide.advance(1 / 60)
            tide.paint()
            if order.last != tide.selected { order.append(tide.selected) }
        }
        await wait(300)
        for index in Set(order) {
            // 最右边那张可能只露出一截，中心在屏幕外：指针只到得了扫过的范围。
            let rest = tide.restingPoint(of: index), place = CGPoint(x: min(rest.x, tide.trayFrame.maxX - 40), y: rest.y)
            point(at: place.x, place.y); await wait(200)
            if tide.selected != index || !tide.shownFrame(of: index).insetBy(dx: -4, dy: 0).contains(place) { outside += 1 }
        }
        check(order == order.sorted() && Set(order).count == order.count && order.count >= 4, "指针扫过 \(order.count) 张，一路向前没有来回跳")
        check(tide.scrollOffset == still, "指针移动时内容不会自己滚")
        check(outside == 0, "指到哪张，浮起的就是指针底下那张")
        let risen = tide.selected, above = CGPoint(x: tide.shownFrame(of: risen).midX, y: tide.trayFrame.minY - 20)
        point(at: above.x, above.y); await wait(120)
        check(tide.selected == risen, "移到高出玻璃的那一截上，不会丢掉")

        // 触控板：手指滑、抬起、惯性、停下，逐帧看有没有回跳。
        tide.selectEdge(last: false); await wait(500)
        var path: [CGFloat] = [], picks: [Int] = []
        func note() { path.append(tide.scrollOffset); if picks.last != tide.selected { picks.append(tide.selected) } }
        swipe(-8, phase: 1); note()
        for _ in 0..<14 { swipe(-22, phase: 2); await wait(16); note() }
        swipe(0, phase: 4); note(); await wait(34); note()
        var push = 20.0
        swipe(-20, momentum: 1); note()
        while push > 1 { swipe(Int32(-push), momentum: 2); await wait(16); note(); push *= 0.86 }
        swipe(0, momentum: 3); note()
        for _ in 0..<20 { await wait(16); note() }
        let worst = zip(path, path.dropFirst()).map { $1 - $0 }.min() ?? 0
        check(worst > -0.01 && (path.last ?? 0) > 300, String(format: "触控板一路向前滑了 %.0f 点，最大回跳 %.2f 点", path.last ?? 0, max(0, -worst)))
        check(picks == picks.sorted(), "滑动时选中的也没有来回跳")
        check(tide.isAtRest, "松手后停在原处，不吸附")
        // 拉过头要能弹回来。
        for _ in 0..<12 { swipe(60, phase: 2); await wait(8) }
        for _ in 0..<12 { swipe(60, phase: 2); await wait(8) }
        swipe(0, phase: 4); await settled { tide.isAtRest }
        check(abs(tide.scrollOffset) < 0.6, "拉过头会弹回开头")

        if let shot = (0..<tide.passageCount).first(where: { tide.firstClip(at: $0).isScreenshot }) {
            tide.pick(shot); await wait(150)
            editor.insertText(" ", replacementRange: anywhere); await wait(320)
            check(tide.isHidden && hasKeyboard, "空格：截图归位")
            editor.insertText(" ", replacementRange: anywhere); await wait(320)
            check(!tide.isHidden && controller.isOpen, "再按空格收回")
        }
        if let text = (0..<tide.passageCount).first(where: { tide.firstClip(at: $0).kind == .text }) {
            tide.pick(text)
            editor.insertText(" ", replacementRange: anywhere); await wait(60); await settled { tide.isAtRest }
            check(tide.stage == .piece && tide.isAtRest, "空格：文字放大看，停得稳")
            press(#selector(NSResponder.cancelOperation(_:))); await wait(350)
            check(tide.stage == .row && controller.isOpen, "Esc 先退回一行")
        }

        tide.pick(6)
        let next = tide.firstClip(at: 7).id, total = library.clips.count
        press(#selector(NSResponder.deleteToBeginningOfLine(_:)))
        check(tide.selectedClip?.id == next && library.clips.count == total - 1, "删掉一件，停在相邻那件")
        command("z", 6); await wait(160)
        check(library.clips.count == total, "⌘Z 要回来")

        // 固定到“常用”。
        if let target = (4..<tide.passageCount).first(where: { tide.firstClip(at: $0).kind == .text && tide.firstClip(at: $0).pinnedAt == nil }) {
            let clip = tide.firstClip(at: target), newest = tide.firstClip(at: 0).id
            tide.pick(target)
            command("p", 35); await wait(120)
            check(tide.homeIndex == 1 && tide.selected == 0 && tide.selectedClip?.id == clip.id, "⌘P 固定后，选中的跟着它到了最左边")
            command("p", 35); await wait(120)
            check(tide.homeIndex == 0 && tide.selected == target && tide.selectedClip?.id == clip.id, "再按一次 ⌘P，回到原来的位置")
            command("p", 35); await wait(120)
            controller.close(); await wait(300); controller.open(); await wait(400); await settled { tide.isAtRest }
            check(tide.selectedClip?.id == newest && tide.shownFrame(of: tide.homeIndex).minX < tide.trayFrame.minX + 90, "有了常用，打开时仍停在最新的一件，还在最左边")
            press(#selector(NSResponder.moveLeft(_:)))
            check(tide.selectedClip?.id == clip.id, "往左一步就是常用")
            press(#selector(NSResponder.moveRight(_:))); await wait(300); await settled { tide.isAtRest }
            check(tide.selectedClip?.id == newest, "往右回到最新的一件")
            // 点“常用”两个字是过去，不是拿走最近的那张。
            let porch = tide.convert(tide.porchPoint, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: porch, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { tide.mouseDown(with: event) } else { tide.mouseUp(with: event) }
            }
            check(controller.isOpen && tide.selectedClip?.id == clip.id, "点“常用”会过去，不会误拿")
            editor.insertText("常用", replacementRange: anywhere); await wait(200)
            check(library.clips.map(\.id) == [clip.id] && tide.homeIndex == 0, "搜“常用”只剩固定的")
            press(#selector(NSResponder.cancelOperation(_:))); await wait(200)
            tide.pick(0); command("p", 35); await wait(150)
            check(library.pinned.isEmpty && tide.homeIndex == 0, "取消固定后，常用区收起")
        }

        var times: [Double] = []
        for i in 0..<240 {
            if i % 6 == 0 { tide.pick((i / 6) % tide.passageCount) }
            times.append(Double(clock.measure { tide.advance(1 / 60); tide.paint() }.components.attoseconds) / 1e15)
            if i % 8 == 0 { await wait(1) }
        }
        times.sort()
        check(demo.quiet || times[228] < 8.3, String(format: "浪每帧 p50 %.2f / p95 %.2f / p99 %.2f / 最大 %.2f 毫秒", times[120], times[228], times[237], times[239]))

        if let sentence = (0..<tide.passageCount).first(where: { tide.firstClip(at: $0).kind == .text }) { tide.pick(sentence) }
        let expected = tide.selectedClip?.text ?? ""
        press(#selector(NSResponder.insertNewline(_:))); await wait(60)
        check(!expected.isEmpty && pasteboard.string(forType: .string) == expected && !controller.isOpen, "回车写进剪贴板")
        await wait(260)
        check(!controller.panel.isVisible, "四分之一秒内把键盘还给原来的应用")
        for _ in 0..<20 { controller.toggle(); await wait(12) }
        await wait(300)
        check(!controller.isOpen && !controller.panel.isVisible, "快速开合二十次，状态不乱")

        // 复制一个图片文件：卡片上看得到画面，拿走时给出去的仍是文件本身。
        let file = FileManager.default.temporaryDirectory.appending(path: "预览测试-\(UUID().uuidString.prefix(4)).jpg")
        try FileManager.default.copyItem(at: demo.fixtures.appending(path: "img/photo-ridge.jpg"), to: file)
        await library.add(Capture(clip: Clip(kind: .file, text: file.lastPathComponent, characterCount: 1, title: file.deletingLastPathComponent().path, appName: "访达"), payloads: [Payload(type: "public.file-url", data: Data(file.absoluteString.utf8))]))
        for _ in 0..<30 where library.clips.first?.hasPicture != true { await wait(50) }
        check(library.clips.first?.kind == .file && library.clips.first?.hasPicture == true, "复制的图片文件有预览")
        controller.open(); await wait(250)
        press(#selector(NSResponder.insertNewline(_:))); await wait(320)
        check(pasteboard.string(forType: .fileURL) == file.absoluteString && pasteboard.data(forType: .png) == nil, "拿走的是文件，不是预览图")
        try? FileManager.default.removeItem(at: file)

        controller.wear(.scroll); controller.open(); await wait(200)
        check(controller.board is Board && hasKeyboard, "换成长卷能用")
        controller.wear(.tide); await wait(200); controller.open(); await wait(250)
        check(controller.board is TideSurface && hasKeyboard, "换回 Tide 能用")
        controller.close(); await wait(260)
        log(failures == 0 ? "全部通过" : "\(failures) 项失败")
        return failures == 0
    }

    /// 等到真的停下来，最多三秒。电脑忙的时候动画走得慢，按固定时间检查会冤枉它。
    private static func settled(_ ready: () -> Bool) async {
        for _ in 0..<150 where !ready() { await wait(20) }
    }

    static func run(_ demo: Arguments.Demo) async throws -> Bool {
        output = demo.output
        if let output { try Data().write(to: output) }
        let library = try await Demo.library(demo)
        let pasteboard = NSPasteboard(name: .init("xishi-selftest-\(UUID().uuidString)"))
        let paster = Paster(pasteboard: pasteboard, preferences: Preferences(defaults: UserDefaults(suiteName: "xishi-selftest")!))
        let controller = PanelController(library: library, paster: paster, skin: .scroll), board = controller.board as! Board, field = board.field
        controller.isQuiet = demo.quiet
        if demo.quiet { log("（静默模式：不显示窗口，焦点和流畅度两类检查跳过）") }
        /// 面板是不是握着键盘。静默模式下没有真的显示，不检查这一条。
        var hasKeyboard: Bool { demo.quiet || controller.panel.isKeyWindow }
        await library.preload(library.clips)
        var editor: NSTextView { field.currentEditor() as! NSTextView }
        func press(_ selector: Selector) { editor.doCommand(by: selector) }

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, menuOwner = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier
        // 预热一次，再量呼出。
        controller.open(); await wait(200); controller.close(); await wait(160)
        let clock = ContinuousClock(), opening = clock.measure { controller.open() }
        check(opening < .milliseconds(60), "呼出耗时 \(opening)")
        check(hasKeyboard, "面板拿到键盘")
        // 面板拿到键盘后 `NSApp.isActive` 会变真，但那只是进程内的标记；粘贴会不会贴错地方，要看系统认为谁在最前。
        await wait(200)
        let workspace = NSWorkspace.shared
        let current = workspace.frontmostApplication?.processIdentifier, bar = workspace.menuBarOwningApplication?.processIdentifier, mine = ProcessInfo.processInfo.processIdentifier
        check(!NSRunningApplication.current.isActive && current != mine && bar != mine && (demo.quiet || (current == front && bar == menuOwner)),
              "前台应用和菜单栏都没有变（前台是 \(workspace.frontmostApplication?.localizedName ?? "无")）")
        check(controller.panel.firstResponder === editor, "搜索框从第一刻起就是第一响应者")

        editor.insertText("上", replacementRange: NSRange(location: NSNotFound, length: 0))
        await wait(160)
        check(library.query == "上" && !library.clips.isEmpty && library.clips.count < 22, "打开后立刻打字就能搜，找到 \(library.clips.count) 件")
        check(board.panelFrame.width < 1_390, "结果少时卷面收窄到 \(Int(board.panelFrame.width))")
        press(#selector(NSResponder.cancelOperation(_:)))
        await wait(160)
        check(controller.isOpen && library.query.isEmpty && library.clips.count >= 22, "Esc 先清空搜索，不关面板")

        editor.setMarkedText("jie tu", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await wait(60)
        check(field.isComposing && field.shownText == "jie tu" && library.query.isEmpty, "组字时显示拼音，还不搜索")
        let before = board.selected
        press(#selector(NSResponder.moveRight(_:)))
        check(board.selected == before, "组字时方向键归输入法")
        editor.insertText("截图", replacementRange: editor.markedRange())
        await wait(160)
        check(library.query == "截图" && library.clips.contains { $0.isScreenshot }, "选字后按“截图”搜到 \(library.clips.count) 件")
        press(#selector(NSResponder.cancelOperation(_:)))
        await wait(160)

        board.selectEdge(last: false)
        for _ in 0..<5 { press(#selector(NSResponder.moveRight(_:))) }
        check(board.selected == 5, "右键走五步")
        board.go(to: .day); await wait(420)
        let line = board.layout.places[0][board.selected].line
        press(#selector(NSResponder.moveDown(_:)))
        check(board.layout.places[0][board.selected].line == line + 1, "“一天”里下键换行")
        board.go(to: .row); await wait(420)

        if let shot = board.layout.passages.firstIndex(where: { $0.clips[0].isScreenshot }) {
            board.select(shot); await wait(200)
            editor.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
            await wait(350)
            check(board.isHidden && hasKeyboard && field.shownText.isEmpty, "空格：截图归位，键盘还在手里")
            press(#selector(NSResponder.moveRight(_:)))
            editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            check(board.selected == shot && field.shownText.isEmpty, "归位时误按方向键或打字，不会在背后改动")
            editor.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
            await wait(300)
            check(!board.isHidden && controller.isOpen, "再按空格收回")
        }

        let count = library.clips.count
        press(#selector(NSResponder.deleteToBeginningOfLine(_:)))
        check(library.clips.count == count - 1, "⌘⌫ 删除")
        let undo = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: controller.panel.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)!
        _ = controller.panel.performKeyEquivalent(with: undo)
        await wait(200)
        check(library.clips.count == count, "⌘Z 要回来")

        // 从“复制”到“出现在卷上”，走真正的监听，只是换成私有剪贴板。
        let preferences = Preferences(defaults: UserDefaults(suiteName: "xishi-selftest")!)
        let monitor = PasteboardMonitor(pasteboard: pasteboard, preferences: preferences)
        monitor.onCapture = { capture in Task { await library.add(capture) } }
        monitor.start()
        board.selectEdge(last: false); await wait(200)
        pasteboard.clearContents(); pasteboard.setString("刚刚复制的一句话", forType: .string)
        await wait(420)
        check(library.clips.first?.text == "刚刚复制的一句话" && board.selected == 0 && board.selectedClip?.text == "刚刚复制的一句话", "面板开着时复制，新的一件从左边进来")
        let secret = NSPasteboardItem()
        secret.setString("hunter2", forType: .string)
        secret.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents(); pasteboard.writeObjects([secret])
        await wait(600)
        check(!library.clips.contains { $0.text == "hunter2" }, "标记为密码的内容没有记录")
        monitor.stop()

        // 每帧耗时：滚动加远近，量主线程。
        board.selectEdge(last: false); await wait(300)
        for (name, step) in [("滚动", { (i: Int) in board.measureScroll(by: 34) }), ("远近", { (i: Int) in board.freeze(zoom: 1 + sin(Double(i) / 20)) })] {
            var times: [Double] = []
            for i in 0..<240 {
                let time = clock.measure { step(i) }
                times.append(Double(time.components.attoseconds) / 1e15)
                if i % 8 == 0 { await wait(1) }
            }
            times.sort()
            let p50 = times[120], p95 = times[228], p99 = times[237]
            check(demo.quiet || p95 < 8.3, String(format: "%@每帧 p50 %.2f / p95 %.2f / p99 %.2f / 最大 %.2f 毫秒", name, p50, p95, p99, times[239]))
        }
        board.freeze(zoom: 1); board.go(to: .row); board.selectEdge(last: false); await wait(300)

        // 图片用 ⌘C 拷贝不关面板，再取一件文字。
        if let picture = board.layout.passages.firstIndex(where: { $0.clips[0].kind == .image }) {
            board.select(picture)
            let copy = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: controller.panel.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
            _ = controller.panel.performKeyEquivalent(with: copy)
            await wait(80)
            let original = board.selectedClip?.imageFile.flatMap { try? Data(contentsOf: library.store.url(forFile: $0)) }
            let type: NSPasteboard.PasteboardType = board.selectedClip?.imageFile?.hasSuffix("png") == true ? .png : .init("public.jpeg")
            check(controller.isOpen && original != nil && pasteboard.data(forType: type) == original, "⌘C 拷贝图片，和原件逐字节相同，面板不关")
        }
        if let sentence = board.layout.passages.firstIndex(where: { $0.clips[0].kind == .text }) { board.select(sentence) }
        let expected = board.selectedClip?.text ?? ""
        press(#selector(NSResponder.insertNewline(_:)))
        await wait(60)
        check(!expected.isEmpty && pasteboard.string(forType: .string) == expected, "回车写进剪贴板")
        check(!controller.isOpen && !controller.panel.isVisible, "焦点当场交还，收拢动画在另一个窗口里播")
        await wait(500)
        check(board.window === controller.panel, "动画播完，卷面回到面板")

        // 以下是评审找出来的问题。
        func scroll(_ dy: Int32, phase: Int64, control: Bool) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase)
            event.flags = control ? .maskControl : []
            if let event = NSEvent(cgEvent: event) { board.scrollWheel(with: event) }
        }
        let anywhere = NSRange(location: NSNotFound, length: 0)

        controller.open(); await wait(160)
        check(board.selected == 0 && library.query.isEmpty, "再次展开停在最新的一件")
        if let shot = board.layout.passages.firstIndex(where: { $0.clips[0].isScreenshot }) {
            board.select(shot); await wait(120)
            editor.insertText(" ", replacementRange: anywhere); await wait(200)
            editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: anywhere)
            check(!field.isComposing, "归位时不接受组字")
            controller.toggle(); await wait(160)
            controller.open(); await wait(160)
            check(!board.isHidden, "归位时直接收起，下次展开仍然看得见")
        }
        board.select(6)
        let next = board.layout.passages[7].clips[0].id, after = board.layout.passages[8].clips[0].id
        press(#selector(NSResponder.deleteToBeginningOfLine(_:)))
        check(board.selectedClip?.id == next, "删掉一件后停在相邻那件")
        press(#selector(NSResponder.deleteToBeginningOfLine(_:)))
        check(board.selectedClip?.id == after, "连着删，删的是相邻的，不是最新的")
        for _ in 0..<2 { _ = controller.panel.performKeyEquivalent(with: undo); await wait(60) }

        board.go(to: .piece); await wait(300)
        editor.insertText("绝对搜不到的词", replacementRange: anywhere); await wait(160)
        press(#selector(NSResponder.moveDown(_:))); press(#selector(NSResponder.moveUp(_:)))
        check(library.clips.isEmpty, "没有结果时按上下键不会崩溃")
        press(#selector(NSResponder.cancelOperation(_:))); await wait(160)
        board.go(to: .row); await wait(300)

        scroll(20, phase: 1, control: true); scroll(20, phase: 2, control: true); scroll(0, phase: 4, control: false)
        await settled { board.isAtRest }
        check(board.isAtRest, "缩放途中松开 ⌃，也会落到一档")
        board.go(to: .row); await wait(300)
        editor.insertText("截图", replacementRange: anywhere); await wait(160)
        press(#selector(NSResponder.insertNewline(_:))); await wait(420)
        controller.open(); await wait(20)
        check(library.query.isEmpty && library.clips.count > 20 && board.selected == 0, "搜索后取走，下次展开是完整历史的第一件")
        controller.close(); await wait(160)
        check(KeyLayout.character(for: UInt32(KeyLayout.keyCodeForV), command: true)?.lowercased() == "v", "按当前键盘布局找到 V 键")

        for _ in 0..<20 { controller.toggle(); await wait(12) }
        await wait(300)
        check(!controller.isOpen && board.window === controller.panel, "快速开合二十次，状态不乱")
        controller.open(); await wait(150)
        check(hasKeyboard && controller.panel.alphaValue == 1, "之后还能正常打开")
        controller.close(); await wait(200)
        log(failures == 0 ? "全部通过" : "\(failures) 项失败")
        return failures == 0
    }
}
