import AppKit
import Foundation
import Testing
@testable import ScrollCore

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "scroll-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func text(_ string: String, app: String = "备忘录", at seconds: TimeInterval = 0) -> Capture {
    Capture(clip: Clip(kind: Classifier.kind(of: string), text: string, appName: app, createdAt: Date(timeIntervalSince1970: 1_000_000 + seconds)),
            payloads: [Payload(type: "public.utf8-plain-text", data: Data(string.utf8))])
}

private func picture(_ width: Int, _ height: Int, shade: CGFloat = 0.5, clear: CGFloat = 0) throws -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: shade, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height).insetBy(dx: clear, dy: clear))
    return try #require(ImageFile.png(context.makeImage()!))
}

@Suite struct ClassifierTests {
    @Test(arguments: [
        ("#17305E", Clip.Kind.color), ("rgb(12, 40, 200)", .color), ("#hello", .text), ("https://example.com/a?b=1", .link),
        ("看 https://example.com", .text), ("{\"a\": 1, \"b\": [2]}", .json), ("[1, 2, 3]", .json), ("[待办] 买牛奶", .text),
        ("let a = 1\nlet b = 2\nprint(a + b)", .code), ("select *\nfrom items\nwhere id = 3", .code),
        ("今天开会。\n带上图纸。", .text), ("第一行\n第二行\n第三行", .text),
    ])
    func kinds(_ sample: (String, Clip.Kind)) { #expect(Classifier.kind(of: sample.0) == sample.1) }

    @Test(arguments: [
        ("张伟", Voice.word), ("谢谢！", .word), ("ok", .word), ("482 913", .figure), ("021-6437 8890", .figure), ("¥1,284.50", .figure), ("SF1392847561029", .figure),
        ("2026-12-24", .date), ("a@b.com", .mail), ("npm run build", .command), ("v2.4.1", .command), ("width: 1470px", .command),
        ("/usr/local/bin", .machine), ("9f86d081884c7d659a2feaa0c55ad015a3bf4f1b", .machine), ("上海市长宁区长宁路 1018 号 3 楼", .address),
        ("从这个路口进去，左手第二个门", .verse), ("The best interface is quiet.", .englishLine),
    ])
    func voices(_ sample: (String, Voice)) { #expect(Voice.of(sample.0) == sample.1) }

    @Test func verseKeepsEveryCharacter() {
        for sample in ["从这个路口进去，左手第二个门", "好，那就周四下午三点，会议室换到 B12", "顺丰快递 SF1392847561029", "东侧展墙实测三米零五", "，，，", "SF13928475610291392847561029"] {
            #expect(LineBreaker.verse(sample).joined().filter { !$0.isWhitespace } == sample.filter { !$0.isWhitespace })
        }
        #expect(LineBreaker.verse("从这个路口进去，左手第二个门") == ["从这个路口进去，", "左手第二个门"])
        #expect(LineBreaker.verse("上海市长宁区长宁路 1018 号 3 楼", address: true).first == "上海市长宁区")
    }

    @Test func jsonKeepsKeyOrder() throws {
        let pretty = try #require(JSONLayout.pretty(#"{"z":1,"a":{"k":"v, }"},"list":[]}"#, inlineLimit: 10))
        let z = try #require(pretty.range(of: "\"z\"")), a = try #require(pretty.range(of: "\"a\""))
        #expect(z.lowerBound < a.lowerBound)
        #expect(pretty.contains("\"v, }\""))
    }
}

@Suite struct StoreTests {
    @Test func insertDeduplicatesAndMovesToFront() async throws {
        let store = try ClipStore(directory: scratch())
        let first = try await store.insert(text("甲", at: 0))
        try await store.insert(text("乙", at: 10))
        let again = try await store.insert(text("甲", app: "微信", at: 20))
        #expect(again.id == first.id)
        let clips = try await store.clips()
        #expect(clips.map(\.text) == ["甲", "乙"])
        #expect(clips[0].appName == "微信")
    }

    @Test func searchFindsTwoCharacterChineseWords() async throws {
        let store = try ClipStore(directory: scratch())
        try await store.insert(text("把截图发给我", at: 1))
        try await store.insert(text("100% 完成_1", at: 2))
        var shot = text("占位", at: 3)
        shot.clip.recognizedText = "上传失败，文件超过 25 MB"
        shot.clip.isScreenshot = true
        try await store.insert(shot)
        #expect(try await store.clips(matching: "截图").count == 2)  // 一件原文命中，一件是截图类
        #expect(try await store.clips(matching: "上传 25").count == 1)
        #expect(try await store.clips(matching: "0%").count == 1)
        #expect(try await store.clips(matching: "%").count == 1)
        #expect(try await store.clips(matching: "没有").isEmpty)
    }

    @Test func payloadsSurviveByteForByteAndDeletionRemovesFiles() async throws {
        let directory = try scratch(), store = try ClipStore(directory: directory)
        let big = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let clip = try await store.insert(Capture(clip: Clip(kind: .image, pixelSize: CGSize(width: 9, height: 9)), payloads: [Payload(type: "public.html", data: Data("<b>x</b>".utf8)), Payload(type: "x.big", data: big)], image: .init(data: picture(9, 9), fileExtension: "png")))
        #expect(try await store.payloads(for: clip.id).map(\.data) == [Data("<b>x</b>".utf8), big])
        let files = directory.appending(path: "files").path
        #expect(try FileManager.default.contentsOfDirectory(atPath: files).count == 2)
        try await store.delete([clip.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: files).isEmpty)
        #expect(try await store.count() == 0)
    }

    @Test func deletedTextLeavesTheDisk() async throws {
        let directory = try scratch(), store = try ClipStore(directory: directory)
        let secret = "deleted-marker-7f3a"
        let clip = try await store.insert(text(secret))
        try await store.delete([clip.id])
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasPrefix("history") {
            let data = try Data(contentsOf: directory.appending(path: name))
            #expect(data.range(of: Data(secret.utf8)) == nil, "\(name) 里还能找到已删除的内容")
        }
    }

    @Test func pruneDropsOldOnes() async throws {
        let store = try ClipStore(directory: scratch())
        try await store.insert(text("旧", at: 0))
        try await store.insert(text("新", at: 1_000))
        #expect(try await store.prune(before: Date(timeIntervalSince1970: 1_000_500)) == 1)
        #expect(try await store.clips().map(\.text) == ["新"])
    }
}

/// 全部用私有命名剪贴板，不碰系统剪贴板。
@Suite @MainActor struct PasteboardTests {
    let board = NSPasteboard(name: .init("scroll-test-\(UUID().uuidString)"))
    let source = PasteboardReader.Source(id: "com.example", name: "示例")

    @Test func readsTextWithFormatting() throws {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("你好", forType: .string)
        item.setString("<b>你好</b>", forType: .html)
        board.writeObjects([item])
        let capture = try #require(PasteboardReader().read(board, source: source))
        #expect(capture.clip.text == "你好")
        #expect(capture.payloads.contains { $0.type == "public.html" })
    }

    @Test func skipsPasswordsAndOwnWrites() throws {
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", PasteboardReader.ownType.rawValue] {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("secret", forType: .string)
            item.setData(Data(), forType: .init(marker))
            board.writeObjects([item])
            #expect(PasteboardReader().read(board, source: source) == nil)
        }
    }

    @Test func imageRoundTripIsByteExact() async throws {
        let png = try picture(40, 30)
        board.clearContents()
        board.setData(png, forType: .png)
        let capture = try #require(PasteboardReader().read(board, source: source))
        #expect(capture.clip.kind == .image && capture.clip.pixelSize == CGSize(width: 40, height: 30))
        let store = try ClipStore(directory: scratch())
        let clip = try await store.insert(capture)
        let url = store.url(forFile: try #require(clip.imageFile))
        #expect(PasteboardWriter().write(clip, payloads: try await store.payloads(for: clip.id), image: url, plainTextOnly: false, to: board))
        #expect(board.data(forType: .png) == png)
        #expect(NSBitmapImageRep(data: try #require(board.data(forType: .tiff)))?.pixelsWide == 40)
        #expect(PasteboardReader().read(board, source: source) == nil, "自己写回去的不应再收一遍")
    }

    @Test func plainTextDropsFormatting() throws {
        let clip = Clip(kind: .text, text: "a")
        let payloads = [Payload(type: "public.utf8-plain-text", data: Data("a".utf8)), Payload(type: "public.html", data: Data("<i>a</i>".utf8))]
        #expect(PasteboardWriter().write(clip, payloads: payloads, image: nil, plainTextOnly: true, to: board))
        #expect(board.string(forType: .string) == "a")
        #expect(board.data(forType: .html) == nil)
    }
}

/// 评审找出来的问题，每条留一个测试。
@Suite @MainActor struct RegressionTests {
    let source = PasteboardReader.Source(id: "com.example", name: "示例")

    private func read(_ items: [NSPasteboardItem]) throws -> Capture {
        let board = NSPasteboard(name: .init("scroll-test-\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects(items)
        return try #require(PasteboardReader().read(board, source: source))
    }

    private func item(_ values: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for (type, data) in values { item.setData(data, forType: type) }
        return item
    }

    @Test func longHexDoesNotFreezeTheClassifier() {
        let dump = String(repeating: "deadbeef01", count: 6_400) + "\n" + String(repeating: "0123456789", count: 6_400)
        let elapsed = ContinuousClock().measure { _ = Classifier.kind(of: dump) }
        #expect(elapsed < .milliseconds(200), "\(elapsed)")
    }

    @Test func sameNamedFilesInDifferentFoldersStaySeparate() async throws {
        let store = try ClipStore(directory: scratch())
        for folder in ["A", "B"] {
            let url = Data("file:///tmp/\(folder)/report.txt".utf8)
            try await store.insert(try read([item([(.fileURL, url), (.string, Data("report.txt".utf8))])]))
        }
        try await store.insert(try read([item([(.string, Data("report.txt".utf8))])]))
        #expect(try await store.count() == 3)
    }

    @Test func attachmentsWithTheSamePlaceholderStaySeparate() async throws {
        let store = try ClipStore(directory: scratch())
        for shade in [0.2, 0.8] {
            try await store.insert(try read([item([(.string, Data("\u{FFFC}".utf8)), (.rtfd, try picture(8, 8, shade: shade))])]))
        }
        #expect(try await store.count() == 2)
    }

    @Test func copyingAgainKeepsTheRicherVersion() async throws {
        let directory = try scratch(), store = try ClipStore(directory: directory)
        let first = try await store.insert(try read([item([(.string, Data("一句话".utf8))])]))
        let heavy = Data(repeating: 7, count: 400_000)
        for _ in 0..<2 { try await store.insert(try read([item([(.string, Data("一句话".utf8)), (.html, Data("<b>一句话</b>".utf8)), (.init("x.heavy"), heavy)])])) }
        let payloads = try await store.payloads(for: first.id)
        #expect(try await store.count() == 1)
        #expect(payloads.contains { $0.type == "public.html" })
        // 换下来的大块数据没有留在磁盘上。
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "files").path).count == 1)
    }

    @Test func severalItemsAndSeveralPicturesAllSurvive() async throws {
        let store = try ClipStore(directory: scratch())
        try await store.insert(try read([item([(.string, Data("一".utf8))])]))
        try await store.insert(try read([item([(.string, Data("一".utf8))]), item([(.string, Data("二".utf8))])]))
        #expect(try await store.count() == 2)

        let pictures = try [0.1, 0.5, 0.9].map { try picture(12, 9, shade: $0) }
        let clip = try await store.insert(try read(pictures.map { item([(.png, $0)]) }))
        let single = try await store.insert(try read([item([(.png, pictures[0])])]))
        #expect(single.id != clip.id)
        let board = NSPasteboard(name: .init("scroll-test-\(UUID().uuidString)"))
        #expect(PasteboardWriter().write(clip, payloads: try await store.payloads(for: clip.id), image: clip.imageFile.map { store.url(forFile: $0) }, plainTextOnly: false, to: board))
        #expect(board.pasteboardItems?.compactMap { $0.data(forType: .png) } == pictures)
    }

    @Test func fileReferencesBecomePaths() throws {
        let url = try scratch().appending(path: "稿.txt")
        try Data("一".utf8).write(to: url)
        let reference = try #require((url as NSURL).fileReferenceURL())
        let capture = try read([item([(.fileURL, Data(reference.absoluteString.utf8))])])
        // 编辑器“写新文件再替换”之后，按编号的引用会失效，路径不会。
        try Data("二".utf8).write(to: url, options: .atomic)
        let stored = try #require(URL(dataRepresentation: capture.payloads[0].data, relativeTo: nil))
        #expect(stored.path.hasSuffix("稿.txt") && FileManager.default.fileExists(atPath: stored.path))
    }

    @Test func renamingAScreenshotDoesNotCaptureItAgain() async throws {
        let folder = try scratch(), counter = Counter()
        let watcher = ScreenshotWatcher(folder: folder) { _ in counter.add() }
        await withCheckedContinuation { ready in watcher.start { _ in ready.resume() } }
        try ScreenshotTests.fake("甲.png", in: folder, data: try picture(20, 20), rect: nil)
        try await Task.sleep(for: .milliseconds(120))
        try FileManager.default.moveItem(at: folder.appending(path: "甲.png"), to: folder.appending(path: "乙.png"))
        try await Task.sleep(for: .milliseconds(120))
        watcher.stop()
        #expect(counter.value == 1)
    }

    @Test func guideLinesCanBeTaken() {
        let board = NSPasteboard(name: .init("scroll-test-\(UUID().uuidString)"))
        #expect(PasteboardWriter().write(Clip(id: -1, kind: .text, text: "直接打字"), payloads: [], image: nil, plainTextOnly: false, to: board))
        #expect(board.string(forType: .string) == "直接打字")
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite struct ScreenshotTests {
    @Test func folderFollowsTheNewKeys() {
        let home = URL(filePath: "/Users/demo")
        func path(_ values: [String: Any]) -> String { ScreenshotFolder.resolve(preferences: values, home: home).path }
        #expect(path([:]) == "/Users/demo/Desktop")
        #expect(path(["location": "~/Shots"]) == "/Users/demo/Shots")
        #expect(path(["target-screenshot": "file", "location-screenshot": "/tmp/a"]) == "/tmp/a")
        // 新键已生成时，残留的旧键不算数。
        #expect(path(["target-screenshot": "file", "location": "/tmp/old"]) == "/Users/demo/Desktop")
    }

    /// 按系统的写法造一个截图：先写“.名字”，加属性，再改名。
    static func fake(_ name: String, in folder: URL, data: Data, rect: [Double]?, marked: Bool = true) throws {
        let hidden = folder.appending(path: "." + name)
        try data.write(to: hidden)
        func attach(_ key: String, _ value: Any) throws {
            let plist = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
            _ = plist.withUnsafeBytes { setxattr(hidden.path, key, $0.baseAddress, plist.count, 0, 0) }
        }
        if marked { try attach(ScreenshotAttributes.marker, true) }
        if let rect { try attach(ScreenshotAttributes.rectangle, rect) }
        try FileManager.default.moveItem(at: hidden, to: folder.appending(path: name))
    }

    @Test func watcherDeliversOnlyScreenshots() async throws {
        let folder = try scratch(), png = try picture(200, 100)
        try Self.fake("已有的.png", in: folder, data: png, rect: nil)
        let (stream, continuation) = AsyncStream.makeStream(of: ScreenshotWatcher.Shot.self)
        let watcher = ScreenshotWatcher(folder: folder) { continuation.yield($0) }
        await withCheckedContinuation { ready in watcher.start { _ in ready.resume() } }
        try Self.fake("普通图片.png", in: folder, data: png, rect: nil, marked: false)
        try Self.fake("截屏 1.png", in: folder, data: png, rect: [523, 791, 100, 50])
        let shot = try #require(await stream.first { _ in true })
        watcher.stop()
        #expect(shot.url.lastPathComponent == "截屏 1.png")
        #expect(shot.attributes.rect == CGRect(x: 523, y: 791, width: 100, height: 50))
        let capture = try #require(ScreenshotWatcher.capture(shot))
        #expect(capture.clip.isScreenshot && capture.clip.pixelSize == CGSize(width: 200, height: 100))
    }

    /// 真机上的顺序：文件先出现，几毫秒后才补标记。只在出现那一刻看一眼就会全部漏掉。
    @Test(arguments: [3, 40, 300]) func lateMarkerIsStillAScreenshot(delay: Int) async throws {
        let folder = try scratch(), png = try picture(200, 100), counter = Counter()
        let (stream, continuation) = AsyncStream.makeStream(of: ScreenshotWatcher.Shot.self)
        let watcher = ScreenshotWatcher(folder: folder) { counter.add(); continuation.yield($0) }
        await withCheckedContinuation { ready in watcher.start { _ in ready.resume() } }
        try Self.fake("截屏 2.png", in: folder, data: png, rect: nil, marked: false)
        try await Task.sleep(for: .milliseconds(delay))
        #expect(counter.value == 0)
        try Self.mark(folder.appending(path: "截屏 2.png"), rect: [10, 20, 100, 50])
        let shot = try #require(await stream.first { _ in true })
        #expect(shot.attributes.rect == CGRect(x: 10, y: 20, width: 100, height: 50))
        try await Task.sleep(for: .milliseconds(80))
        watcher.stop()
        #expect(counter.value == 1)
    }

    static func mark(_ url: URL, rect: [Double]) throws {
        for (key, value) in [(ScreenshotAttributes.marker, true as Any), (ScreenshotAttributes.rectangle, rect as Any)] {
            let plist = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
            _ = plist.withUnsafeBytes { setxattr(url.path, key, $0.baseAddress, plist.count, 0, 0) }
        }
    }

    @Test func transparentShadowIsMeasured() throws {
        let url = try scratch().appending(path: "w.png")
        try picture(400, 300, clear: 40).write(to: url)
        let bounds = ImageFile.opaqueBounds(of: try #require(ImageFile.thumbnail(of: url, longEdge: 400)))
        #expect(abs(bounds.minX - 0.1) < 0.01 && abs(bounds.width - 0.8) < 0.01)
        #expect(abs(bounds.minY - 40.0 / 300) < 0.01)
    }

    @Test func burstsBecomeOneVolume() {
        func shot(_ seconds: TimeInterval, _ ocr: String, width: CGFloat = 1_640) -> Clip {
            Clip(kind: .image, createdAt: Date(timeIntervalSince1970: seconds), pixelSize: CGSize(width: width, height: 1_040), isScreenshot: true, recognizedText: ocr)
        }
        let groups = Grouping.group([shot(300, "通用\n键盘"), shot(240, "通用\n声音"), shot(230, "通用\n声音", width: 900), shot(0, "通用\n显示器")])
        #expect(groups.map(\.count) == [2, 1, 1])
        #expect(Grouping.contents(of: groups[0], time: { _ in "?" }) == ["键盘", "声音"])
    }
}

@Suite struct StackTests {
    @Test func shortOnesPairUpFromTheOldEnd() {
        #expect(Grouping.columns([true, true, true, false, true, true]) == [[0], [1, 2], [3], [4, 5]])
        #expect(Grouping.columns([]) == [])
        #expect(Grouping.columns([true, true, true, true], breaks: [2]) == [[0, 1], [2, 3]])
        #expect(Grouping.columns([true, true, true, true], breaks: [1]) == [[0], [1], [2, 3]])
    }

    /// 新来一件短的，旧的搭配一对都不许变。
    @Test func newArrivalKeepsOldPairs() {
        for count in 0..<9 {
            let before = Grouping.columns(Array(repeating: true, count: count)).filter { $0.count == 2 }.map { $0.map { $0 + 1 } }
            let after = Grouping.columns(Array(repeating: true, count: count + 1)).filter { $0.count == 2 }
            #expect(before.allSatisfy(after.contains))
        }
    }

    @Test func onlyRecognizableShortTextFitsHalfACard() {
        func fits(_ text: String, _ kind: Clip.Kind = .text) -> Bool { Typesetter.strip(Clip(kind: kind, text: text)) != nil }
        for text in ["张伟", "2026-12-24", "studio@example.com", "npm run build", "git rebase --continue", "从这个路口进去，左手第二个门", "138 0013 8000", "See you at seven"] { #expect(fits(text), "\(text)") }
        #expect(!fits("展期定在二月十四日至三月三日。主视觉采用三个基本形，红、黄、蓝各占一块，标题压在左上角。印厂要求本周内确认尺寸与出血。"))
        #expect(!fits("第一行\n第二行"))
        #expect(!fits("func a() {}", .code))
    }

    @Test func oldestPicturesGoFirstWhenOverTheLimit() async throws {
        let store = try ClipStore(directory: try scratch())
        for index in 0..<4 {
            _ = try await store.insert(Capture(clip: Clip(kind: .image, createdAt: Date(timeIntervalSince1970: Double(index) * 10), pixelSize: CGSize(width: 9, height: 9)), payloads: [], image: .init(data: Data(repeating: UInt8(index), count: 1_000), fileExtension: "png")))
        }
        _ = try await store.insert(Capture(clip: Clip(kind: .text, text: "最旧的文字", createdAt: Date(timeIntervalSince1970: 0)), payloads: [], image: nil))
        #expect(try await store.pictureBytes() == 4_000)
        #expect(try await store.trimPictures(to: 0) == 0)
        #expect(try await store.trimPictures(to: 2_500) == 2)
        #expect(try await store.clips().map { Int($0.createdAt.timeIntervalSince1970) } == [30, 20, 0])
        #expect(try await store.trimPictures(to: 10) == 1)
        #expect(try await store.count() == 2)
    }
}

@Suite struct PinTests {
    private func image(_ index: Int, bytes: Int = 1_000) -> Capture {
        Capture(clip: Clip(kind: .image, createdAt: Date(timeIntervalSince1970: Double(index) * 10), pixelSize: CGSize(width: 9, height: 9)), payloads: [], image: .init(data: Data(repeating: UInt8(index), count: bytes), fileExtension: "png"))
    }

    @Test func pinnedOnesSurviveEveryCleanup() async throws {
        let store = try ClipStore(directory: try scratch())
        let mail = try await store.insert(text("studio@example.com", at: 10)), old = try await store.insert(text("旧的", at: 20)), picture = try await store.insert(image(1))
        for index in 2..<5 { _ = try await store.insert(image(index)) }
        try await store.setPinned(Date(timeIntervalSince1970: 100), for: picture.id)
        try await store.setPinned(Date(timeIntervalSince1970: 200), for: mail.id)
        #expect(try await store.pinned().map(\.id) == [picture.id, mail.id])
        #expect(try await store.trimPictures(to: 2_500) == 2)
        #expect(try await store.clip(id: picture.id) != nil)
        #expect(try await store.prune(before: .distantFuture) == 2)
        #expect(try await store.clip(id: old.id) == nil)
        #expect(Set(try await store.clips().map(\.id)) == [picture.id, mail.id])
        // 再复制一次，仍然是固定的。
        #expect(try await store.insert(text("studio@example.com", at: 5_000)).pinnedAt != nil)
        #expect(try await store.clips(matching: "常用").count == 2)
        try await store.setPinned(nil, for: mail.id)
        #expect(try await store.pinned().map(\.id) == [picture.id])
        try await store.deleteAll()
        #expect(try await store.count() == 0)
    }

    /// 用上一版的表结构建一个库，新版打开后一件不少，也能固定。
    @Test func oldLibrariesOpenUntouched() async throws {
        let folder = try scratch()
        try FileManager.default.createDirectory(at: folder.appending(path: "files"), withIntermediateDirectories: true)
        do {
            let old = try Connection(path: folder.appending(path: "history.sqlite").path)
            try old.run("""
                CREATE TABLE clip(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, text TEXT NOT NULL, chars INTEGER NOT NULL,
                  title TEXT, app_id TEXT, app_name TEXT NOT NULL, created_at REAL NOT NULL, px_w REAL, px_h REAL, rect_x REAL, rect_y REAL, rect_w REAL, rect_h REAL,
                  is_shot INTEGER NOT NULL, ocr TEXT, image_file TEXT, bytes INTEGER NOT NULL, digest BLOB NOT NULL UNIQUE)
                """)
            for index in 0..<3 { try old.run("INSERT INTO clip(kind,text,chars,app_name,created_at,is_shot,bytes,digest) VALUES('text',?,2,'备忘录',?,0,6,?)", [.text("第\(index)"), .real(Double(index)), .blob(Data([UInt8(index)]))]) }
        }
        for _ in 0..<2 {
            let store = try ClipStore(directory: folder), clips = try await store.clips()
            #expect(clips.map(\.text) == ["第2", "第1", "第0"])
            try await store.setPinned(.now, for: clips[0].id)
            #expect(try await store.pinned().count == 1)
        }
    }
}

@Suite struct LayoutTests {
    static func passages(_ count: Int) -> [Passage] {
        (0..<count).map { index in
            let size: PassageSize = switch index % 4 {
            case 0: .image(CGSize(width: 1_000, height: 590))
            case 1: .text(CGSize(width: 210, height: 72), day: 0.6, pieceScale: 1.9, piece: nil)
            case 2: .image(CGSize(width: 330, height: 76))
            default: .color
            }
            return Passage(clips: [Clip(id: Int64(index), kind: .text)], size: size, dayLabel: index > 0 && index % 17 == 0 ? "昨天" : nil)
        }
    }

    @Test func everythingStandsOnOneLine() {
        let layout = ScrollLayout(passages: Self.passages(40))
        let row = layout.places[Stage.row.rawValue]
        #expect(Set(row.map(\.ground)).count == 1)
        for (left, right) in zip(row, row.dropFirst()) { #expect(left.x + left.span < right.x) }
        for place in layout.places[Stage.day.rawValue] {
            #expect(place.x + place.span <= layout.metrics.maxWidth)
            #expect(place.top >= 0 && place.ground - place.height >= place.top - 0.5)
        }
    }

    @Test func picturesNeverGrow() {
        let layout = ScrollLayout(passages: [])
        for stage in Stage.allCases {
            let small = layout.pictureSize(CGSize(width: 330, height: 76), stage: stage)
            #expect(small.width <= 330 && small.height <= 76)
        }
        #expect(layout.pictureSize(CGSize(width: 1_000, height: 590), stage: .row).height == 262)
    }

    @Test func textOnlyRowIsShorter() {
        let texts = (0..<6).map { Passage(clips: [Clip(id: Int64($0), kind: .text)], size: .text(CGSize(width: 180, height: 60), day: 0.6, pieceScale: 2, piece: nil)) }
        let short = ScrollLayout(passages: texts), mixed = ScrollLayout(passages: Self.passages(6))
        #expect(short.height(at: .row, around: 0) < mixed.height(at: .row, around: 0))
        #expect(ScrollLayout(passages: Array(texts.prefix(1))).width(at: .row, minimum: 480) == 480)
    }

    @Test func hitTestingAlwaysFindsAUnit() {
        let layout = ScrollLayout(passages: Self.passages(30))
        #expect(layout.passage(at: CGPoint(x: 40, y: 100), stage: .row) == 0)
        for stage in Stage.allCases where stage != .piece {
            for (index, place) in layout.places[stage.rawValue].enumerated() {
                #expect(layout.passage(at: CGPoint(x: place.x + place.span / 2, y: place.ground - 4), stage: stage) == index)
            }
        }
    }

    @Test func springSettlesWithoutOvershoot() {
        var spring = Spring(0), peak: CGFloat = 0, frames = 0
        spring.target = 1
        while !spring.isSettled, frames < 600 { spring.advance(1 / 60, response: 0.26); peak = max(peak, spring.value); frames += 1 }
        #expect(peak <= 1.001 && frames < 60)
    }

    @Test func layoutOfThousandsIsFast() {
        let passages = Self.passages(5_000)
        let elapsed = ContinuousClock().measure { _ = ScrollLayout(passages: passages) }
        #expect(elapsed < .milliseconds(120))
    }

    @Test func timeReadsNaturally() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 14, minute: 20)))
        let words = TimeWords(now: now, calendar: calendar)
        #expect(words.short(now.addingTimeInterval(-20)) == "刚刚")
        #expect(words.short(now.addingTimeInterval(-720)) == "12 分钟前")
        #expect(words.short(now.addingTimeInterval(-7_300)) == "2 小时前")
        #expect(words.short(now.addingTimeInterval(-13 * 3_600)) == "1:20")
        #expect(words.short(now.addingTimeInterval(-20 * 3_600)) == "昨天 18:20")
        #expect(words.day(now.addingTimeInterval(-3 * 86_400)) == "周一")
        #expect(words.day(now.addingTimeInterval(-30 * 86_400)) == "11月24日")
    }
}
