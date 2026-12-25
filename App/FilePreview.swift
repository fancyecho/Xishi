import AppKit
import QuickLookThumbnailing
import ScrollCore
import UniformTypeIdentifiers

/// 给复制的文件做一张预览。图片直接解码，其余（PDF、文稿、视频）交给系统的快速查看。
enum FilePreview {
    struct Result: Sendable {
        var data: Data, fileExtension: String, pixelSize: CGSize
        var screenRect: CGRect?, isScreenshot: Bool
    }

    nonisolated static let longEdge = 2_200

    nonisolated static func make(for url: URL) async -> Result? {
        guard let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey, .fileSizeKey]), values.isDirectory != true || values.contentType?.conforms(to: .package) == true, let type = values.contentType else { return nil }
        if type.conforms(to: .image), (values.fileSize ?? 0) < 120_000_000, let size = ImageFile.pixelSize(of: url), let image = ImageFile.thumbnail(of: url, longEdge: longEdge) {
            let shot = ScreenshotAttributes(url: url)
            return encode(image).map { Result(data: $0.0, fileExtension: $0.1, pixelSize: size, screenRect: shot?.rect, isScreenshot: shot != nil) }
        }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 900, height: 900), scale: 2, representationTypes: .thumbnail)
        guard let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = made.cgImage
        return encode(image).map { Result(data: $0.0, fileExtension: $0.1, pixelSize: CGSize(width: image.width, height: image.height), screenRect: nil, isScreenshot: false) }
    }

    /// 有透明就存 PNG，没有就存 JPEG，省地方。
    private nonisolated static func encode(_ image: CGImage) -> (Data, String)? {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        if !opaque { return ImageFile.png(image).map { ($0, "png") } }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(target) ? (data as Data, "jpg") : nil
    }
}
