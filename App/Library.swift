import AppKit
import ScrollCore
import Vision

/// 历史记录在界面这一侧的样子：当前这一屏的条目、图片缓存、识别出的文字。
@MainActor
final class Library {
    let store: ClipStore
    private(set) var clips: [Clip] = []
    /// 固定到“常用”的，先固定的在前。`clips` 里也照样有它们。
    private(set) var pinned: [Clip] = []
    private(set) var query = ""
    private var reachedEnd = false
    private var token = 0
    private let page = 240
    var recognizesText = true

    /// 条目变了。`arrived` 是刚收到的那一件。
    var onChange: ((_ arrived: Clip?) -> Void)?
    var onImage: ((Int64) -> Void)?

    init(store: ClipStore) { self.store = store }

    func start() async { await reload() }

    func search(_ text: String) {
        guard text != query else { return }
        query = text
        Task { await reload() }
    }

    func reload(arrived: Clip? = nil) async {
        token += 1
        let mine = token, limit = max(page, query.isEmpty ? clips.count : 0)
        guard let found = try? await store.clips(matching: query, limit: limit), mine == token else { return }
        let fixed = (try? await store.pinned()) ?? []
        guard mine == token else { return }
        pinned = fixed.filter { !hidden.contains($0.id) }
        reachedEnd = found.count < limit
        clips = found.filter { !hidden.contains($0.id) } + (query.isEmpty && reachedEnd ? guides : [])
        onChange?(arrived)
        previewFiles()
    }

    /// 复制的文件还没有预览图的，在后台一个个补上。每件只试一次。
    private var tried: Set<Int64> = []
    var previewsFiles = true

    private func previewFiles() {
        guard previewsFiles else { return }
        let waiting = clips.prefix(40).filter { $0.kind == .file && $0.imageFile == nil && $0.characterCount == 1 && !tried.contains($0.id) }
        guard !waiting.isEmpty else { return }
        waiting.forEach { tried.insert($0.id) }
        Task {
            for clip in waiting {
                guard let payloads = try? await store.payloads(for: clip.id), let url = payloads.first(where: { $0.type == "public.file-url" }).flatMap({ URL(dataRepresentation: $0.data, relativeTo: nil) }),
                      let made = await FilePreview.make(for: url),
                      let updated = try? await store.setPreview(made.data, fileExtension: made.fileExtension, pixelSize: made.pixelSize, screenRect: made.screenRect, isScreenshot: made.isScreenshot, for: clip.id) else { continue }
                if let index = clips.firstIndex(where: { $0.id == clip.id }) { clips[index] = updated }
                if let index = pinned.firstIndex(where: { $0.id == clip.id }) { pinned[index] = updated }
                onChange?(nil)
                if recognizesText { recognize(updated) }
            }
        }
    }

    // MARK: 暂时藏起来的、只在界面上存在的

    private var hidden: Set<Int64> = []
    /// 首次打开时排在卷尾的几句说明。编号是负数，不入库。
    var guides: [Clip] = []

    func hide(_ id: Int64) {
        hidden.insert(id)
        guides.removeAll { $0.id == id }
        clips.removeAll { $0.id == id }
        pinned.removeAll { $0.id == id }
        onChange?(nil)
    }

    /// 固定到“常用”，已经固定的就取消。
    func togglePin(_ clip: Clip) async {
        guard clip.id > 0, (try? await store.setPinned(clip.pinnedAt == nil ? .now : nil, for: clip.id)) != nil else { return }
        await reload()
    }

    func unhide(_ id: Int64) {
        hidden.remove(id)
        Task { await reload() }
    }

    /// 超过预览长度的文字，拖出前先把全文取来。
    private var fullTexts: [Int64: String] = [:]
    func fullText(of clip: Clip) -> String? { clip.characterCount <= clip.text.count ? clip.text : fullTexts[clip.id] }

    private var files: [Int64: [URL]] = [:]
    func fileURLs(of clip: Clip) -> [URL]? { files[clip.id] }

    func prepareFullText(of clip: Clip) {
        if clip.kind == .file, files[clip.id] == nil {
            Task {
                guard let payloads = try? await store.payloads(for: clip.id) else { return }
                files = [clip.id: payloads.filter { $0.type == "public.file-url" }.compactMap { URL(dataRepresentation: $0.data, relativeTo: nil) }]
            }
            return
        }
        guard fullText(of: clip) == nil, clip.kind != .image else { return }
        Task {
            guard let payloads = try? await store.payloads(for: clip.id) else { return }
            fullTexts = [clip.id: PasteboardWriter.plainText(clip, payloads: payloads) ?? clip.text]
        }
    }

    /// 收起后只留最近的一页，下次打开又快又省。
    func trim() {
        guard query.isEmpty, clips.count > page else { return }
        clips = Array(clips.prefix(page))
        reachedEnd = false
        onChange?(nil)
    }

    func loadMore() {
        guard !reachedEnd else { return }
        reachedEnd = true
        let mine = token, offset = clips.count
        Task {
            guard let next = try? await store.clips(matching: query, limit: page, offset: offset + hidden.count), mine == token else { return }
            let known = Set(clips.map(\.id))
            clips += next.filter { !known.contains($0.id) }
            reachedEnd = next.count < page
            onChange?(nil)
        }
    }

    @discardableResult
    func add(_ capture: Capture, announce: Bool = true) async -> Clip? {
        guard let clip = try? await store.insert(capture) else { return nil }
        if announce { await reload(arrived: clip) }
        if clip.kind == .image, clip.recognizedText == nil, recognizesText { recognize(clip) }
        return clip
    }

    func remove(_ ids: [Int64]) async {
        try? await store.delete(ids)
        hidden.subtract(ids)
        DragOut.clean(ids)
        ids.forEach { images.removeObject(forKey: Self.key($0, 0) as NSString); images.removeObject(forKey: Self.key($0, 1) as NSString) }
        await reload()
    }

    // MARK: 图片

    struct Picture {
        var image: CGImage
        /// 裁掉窗口截图的透明阴影后，原图的点尺寸。
        var pointSize: CGSize
    }

    final class Box { let picture: Picture; init(_ picture: Picture) { self.picture = picture } }
    private let images: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.totalCostLimit = 220 * 1_024 * 1_024
        return cache
    }()
    private var loading: Set<String> = []
    /// 裁剪后的点尺寸要在排版前就知道，量一次记住。
    private var sizes: [Int64: CGSize] = [:]

    private static func key(_ id: Int64, _ level: Int) -> String { "\(id)-\(level)" }

    /// `level` 0 给“一天”“一行”，1 给“一件”。没准备好时先返回小图，准备好了再通知。
    func picture(for clip: Clip, level: Int) -> Picture? {
        let key = Self.key(clip.id, level)
        if let hit = images.object(forKey: key as NSString) { return hit.picture }
        load(clip, level: level)
        return level == 1 ? images.object(forKey: Self.key(clip.id, 0) as NSString)?.picture : nil
    }

    func load(_ clip: Clip, level: Int) {
        let key = Self.key(clip.id, level)
        guard !loading.contains(key), let name = clip.imageFile else { return }
        loading.insert(key)
        let url = store.url(forFile: name), scale = Self.scale(of: clip)
        Task.detached(priority: .userInitiated) {
            let picture = Self.decode(url, level: level, scale: scale, pixelSize: clip.pixelSize ?? CGSize(width: 1, height: 1))
            await self.finish(picture, clip: clip, key: key)
        }
    }

    /// 面板打开前把头一屏的图准备好，第一帧就完整。
    func preload(_ clips: [Clip]) async {
        await withTaskGroup(of: (Clip, Picture?).self) { group in
            for clip in clips where clip.imageFile != nil && images.object(forKey: Self.key(clip.id, 0) as NSString) == nil {
                let url = store.url(forFile: clip.imageFile!), scale = Self.scale(of: clip)
                group.addTask(priority: .userInitiated) { (clip, Self.decode(url, level: 0, scale: scale, pixelSize: clip.pixelSize ?? CGSize(width: 1, height: 1))) }
            }
            for await (clip, picture) in group { finish(picture, clip: clip, key: Self.key(clip.id, 0)) }
        }
    }

    private func finish(_ picture: Picture?, clip: Clip, key: String) {
        loading.remove(key)
        guard let picture else { return }
        images.setObject(Box(picture), forKey: key as NSString, cost: picture.image.width * picture.image.height * 4)
        sizes[clip.id] = picture.pointSize
        onImage?(clip.id)
    }

    /// 图片的点尺寸。截图用记录下来的屏幕范围推算倍率，其余按 2 倍屏算。
    func pointSize(of clip: Clip) -> CGSize {
        if let size = sizes[clip.id] { return size }
        let pixels = clip.pixelSize ?? CGSize(width: 200, height: 200), scale = Self.scale(of: clip)
        return CGSize(width: pixels.width / scale, height: pixels.height / scale)
    }

    nonisolated static func scale(of clip: Clip) -> CGFloat {
        guard let pixels = clip.pixelSize, let rect = clip.screenRect, rect.width > 0 else { return 2 }
        let ratio = pixels.width / rect.width
        return ratio < 1.5 ? 1 : 2
    }

    nonisolated private static func decode(_ url: URL, level: Int, scale: CGFloat, pixelSize: CGSize) -> Picture? {
        let tall = pixelSize.height > pixelSize.width * 3
        let longEdge: CGFloat = if tall { min(pixelSize.height, max(pixelSize.width, 400) / max(pixelSize.width, 1) * pixelSize.height, level == 0 ? 6_000 : 12_000) } else { level == 0 ? 960 : 2_200 }
        guard let image = ImageFile.thumbnail(of: url, longEdge: Int(longEdge)) else { return nil }
        let bounds = ImageFile.opaqueBounds(of: image)
        var points = CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
        guard bounds.width < 0.999 || bounds.height < 0.999 else { return Picture(image: image, pointSize: points) }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let box = CGRect(x: bounds.minX * w, y: bounds.minY * h, width: bounds.width * w, height: bounds.height * h).integral
        points = CGSize(width: points.width * bounds.width, height: points.height * bounds.height)
        return image.cropping(to: box).map { Picture(image: $0, pointSize: points) }
    }

    // MARK: 识别图中文字（只在本机）

    private func recognize(_ clip: Clip) {
        guard let name = clip.imageFile else { return }
        let url = store.url(forFile: name), store = store
        Task.detached(priority: .utility) { [weak self] in
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
            guard let found = try? await request.perform(on: url) else { return }
            let text = found.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            try? await store.setRecognizedText(text, for: clip.id)
            await self?.recognized(text, id: clip.id)
        }
    }

    private func recognized(_ text: String, id: Int64) {
        guard !text.isEmpty, let index = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[index].recognizedText = text
        onChange?(nil)
    }
}
