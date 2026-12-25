import CoreGraphics
import Foundation

/// 卷上的一件东西。只装显示和搜索要用的内容；原始数据留在 `ClipStore` 里，取走时再读。
public struct Clip: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case text, link, code, json, color, file, image
    }

    public var id: Int64
    public var kind: Kind
    /// 显示用的文字，最长 `Clip.previewLimit` 个字符。
    public var text: String
    public var characterCount: Int
    public var title: String?
    public var appID: String?
    public var appName: String
    public var createdAt: Date
    public var pixelSize: CGSize?
    /// 截图当初在屏幕上的位置：全局坐标，单位是点，原点在主屏左上角。
    public var screenRect: CGRect?
    public var isScreenshot: Bool
    public var recognizedText: String?
    /// 图片原件在存储目录里的文件名。
    public var imageFile: String?
    public var byteCount: Int
    /// 什么时候固定到“常用”的；空就是没固定。
    public var pinnedAt: Date?

    public static let previewLimit = 4_000

    /// 有画面可看：图片，或者生成过预览的文件。
    public var hasPicture: Bool { kind == .image || (kind == .file && imageFile != nil) }

    public init(
        id: Int64 = 0, kind: Kind, text: String = "", characterCount: Int? = nil, title: String? = nil,
        appID: String? = nil, appName: String = "", createdAt: Date = .now, pixelSize: CGSize? = nil,
        screenRect: CGRect? = nil, isScreenshot: Bool = false, recognizedText: String? = nil,
        imageFile: String? = nil, byteCount: Int = 0, pinnedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.characterCount = characterCount ?? text.count
        self.title = title
        self.appID = appID
        self.appName = appName
        self.createdAt = createdAt
        self.pixelSize = pixelSize
        self.screenRect = screenRect
        self.isScreenshot = isScreenshot
        self.recognizedText = recognizedText
        self.imageFile = imageFile
        self.byteCount = byteCount
        self.pinnedAt = pinnedAt
    }
}

/// 剪贴板上一种格式的原始数据，逐字节保留。
public struct Payload: Hashable, Sendable {
    /// 剪贴板允许一次放多件；同一件的不同格式共用一个序号。
    public var item: Int
    public var type: String
    public var data: Data

    public init(item: Int = 0, type: String, data: Data) {
        self.item = item
        self.type = type
        self.data = data
    }
}

/// 刚收到、还没入库的内容。
public struct Capture: Sendable {
    public var clip: Clip
    public var payloads: [Payload]
    /// 图片原件，单独存成文件。
    public var image: ImageOriginal?

    public struct ImageOriginal: Sendable {
        public var data: Data
        public var fileExtension: String
        public init(data: Data, fileExtension: String) {
            self.data = data
            self.fileExtension = fileExtension
        }
    }

    public init(clip: Clip, payloads: [Payload], image: ImageOriginal? = nil) {
        self.clip = clip
        self.payloads = payloads
        self.image = image
    }
}
