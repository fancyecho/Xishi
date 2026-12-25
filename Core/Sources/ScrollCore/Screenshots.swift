import Foundation

/// 系统把截图存在哪里。
public enum ScreenshotFolder {
    /// macOS 27 换了偏好键：有 `target-screenshot` 时只认 `location-screenshot`，没设就是桌面；
    /// 没有 `target-screenshot` 才看旧的 `location`。照旧顺序回落会监视错文件夹。
    public static func resolve(preferences: [String: Any], home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let key = preferences["target-screenshot"] != nil ? "location-screenshot" : "location"
        guard let path = preferences[key] as? String, !path.isEmpty else { return home.appending(path: "Desktop") }
        if path.hasPrefix("file://"), let url = URL(string: path) { return url.standardizedFileURL }
        if path == "~" || path.hasPrefix("~/") { return home.appending(path: String(path.dropFirst(2))).standardizedFileURL }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    public static func current() -> URL {
        let domain = "com.apple.screencapture" as CFString
        CFPreferencesAppSynchronize(domain)
        let keys = ["target-screenshot", "location-screenshot", "location"]
        let values = keys.compactMap { key in CFPreferencesCopyAppValue(key as CFString, domain).map { (key, $0 as Any) } }
        return resolve(preferences: Dictionary(uniqueKeysWithValues: values))
    }
}

/// 截图文件自带的扩展属性。不靠文件名判断，因为文件名随系统语言变。
public struct ScreenshotAttributes: Hashable, Sendable {
    public var rect: CGRect?

    static let marker = "com.apple.metadata:kMDItemIsScreenCapture"
    static let rectangle = "com.apple.metadata:kMDItemScreenCaptureGlobalRect"

    public init?(url: URL) {
        guard Self.value(Self.marker, at: url) != nil else { return nil }
        if let numbers = Self.value(Self.rectangle, at: url) as? [NSNumber], numbers.count == 4 {
            let v = numbers.map(\.doubleValue)
            if v[2] > 0, v[3] > 0 { rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) }
        }
    }

    private static func value(_ name: String, at url: URL) -> Any? {
        url.withUnsafeFileSystemRepresentation { path -> Any? in
            guard let path else { return nil }
            let length = getxattr(path, name, nil, 0, 0, 0)
            guard length > 0 else { return nil }
            var data = Data(count: length)
            let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, length, 0, 0) }
            guard read == length else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil)
        }
    }
}

/// 监视截图文件夹，新截图一落盘就交出来。
///
/// 系统先写同目录的“.文件名”再改名，所以文件名出现时内容已完整；但“这是截图”的标记是改名之后几毫秒才补上的，
/// 而补标记不会再触发文件夹的变化通知。因此第一眼没看到标记不能下结论，要再等一等。
public final class ScreenshotWatcher: @unchecked Sendable {
    public struct Shot: Sendable {
        public var url: URL
        public var attributes: ScreenshotAttributes
        public var createdAt: Date
    }

    public enum Failure: Error { case cannotOpen(URL) }

    private let folder: URL
    private let onShot: @Sendable (Shot) -> Void
    private let queue = DispatchQueue(label: "app.xishi.screenshots", qos: .userInitiated)
    private var source: DispatchSourceFileSystemObject?
    private var known: Set<String> = []
    /// 改了名字还是同一个文件，不能当成新截图再收一遍。
    private var knownFiles: Set<UInt64> = []

    public init(folder: URL, onShot: @escaping @Sendable (Shot) -> Void) {
        self.folder = folder
        self.onShot = onShot
    }

    deinit { source?.cancel() }

    /// 打开桌面这类受保护的文件夹时，系统可能弹窗并一直等到用户回答，所以放在自己的队列里。
    public func start(completion: (@Sendable (Result<Void, Failure>) -> Void)? = nil) {
        queue.async { [self] in
            let descriptor = open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else { completion?(.failure(.cannotOpen(folder))); return }
            known = Set(names())
            knownFiles = Set(known.compactMap(fileNumber))
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: queue)
            source.setEventHandler { [weak self] in self?.scan() }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            self.source = source
            completion?(.success(()))
        }
    }

    public func stop() {
        queue.async { [self] in
            source?.cancel()
            source = nil
        }
    }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    private func fileNumber(_ name: String) -> UInt64? {
        var info = stat()
        return lstat(folder.appending(path: name).path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    private func scan() {
        let present = names()
        let fresh = present.filter { name in
            guard !known.contains(name) else { return false }
            guard let number = fileNumber(name) else { return true }
            return knownFiles.insert(number).inserted
        }
        known = Set(present)
        for name in fresh { examine(name) }
    }

    /// 每次再看之前等多久，单位毫秒。实测标记晚 3 到 8 毫秒，后面几次留给系统很忙的时候。
    private static let patience = [4, 10, 25, 60, 150, 400, 1_000, 2_500]

    private func examine(_ name: String, attempt: Int = 0) {
        let url = folder.appending(path: name), shot = Self.shot(at: url)
        // 标记和范围是先后写的，刚看到标记时范围可能还差一步。
        if let shot, shot.attributes.rect != nil || attempt >= 2 { onShot(shot); return }
        guard attempt < Self.patience.count, FileManager.default.fileExists(atPath: url.path) else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.patience[attempt])) { [weak self] in
            guard let self, source != nil else { return }
            examine(name, attempt: attempt + 1)
        }
    }

    static func shot(at url: URL) -> Shot? {
        guard let attributes = ScreenshotAttributes(url: url) else { return nil }
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
        return Shot(url: url, attributes: attributes, createdAt: created)
    }

    /// 文件夹里最近的几张，给第一次打开时用。
    public static func recent(in folder: URL, since date: Date, limit: Int) -> [Shot] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []
        return Array(urls.compactMap(shot).filter { $0.createdAt >= date }.sorted { $0.createdAt > $1.createdAt }.prefix(limit))
    }

    public static func capture(_ shot: Shot, source: PasteboardReader.Source = .init(id: "com.apple.screencaptureui", name: "截图")) -> Capture? {
        guard let data = try? Data(contentsOf: shot.url), let size = ImageFile.pixelSize(of: data) else { return nil }
        let clip = Clip(kind: .image, title: shot.url.lastPathComponent, appID: source.id, appName: source.name, createdAt: shot.createdAt,
                        pixelSize: size, screenRect: shot.attributes.rect, isScreenshot: true)
        return Capture(clip: clip, payloads: [], image: .init(data: data, fileExtension: shot.url.pathExtension.lowercased()))
    }
}
