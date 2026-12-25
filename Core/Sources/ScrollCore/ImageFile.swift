import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 图片解码。每次降采样要二三十毫秒，只能在后台调用。
public enum ImageFile {
    public static func pixelSize(of data: Data) -> CGSize? { CGImageSourceCreateWithData(data as CFData, nil).flatMap(size) }
    public static func pixelSize(of url: URL) -> CGSize? { CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(size) }

    private static func size(_ source: CGImageSource) -> CGSize? {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0
        else { return nil }
        let turned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// 长边不超过 `longEdge` 像素的缩略图；原图更小就按原大小，不放大。
    public static func thumbnail(of url: URL, longEdge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ] as CFDictionary)
    }

    /// 图片四周完全透明的边（窗口截图自带的阴影），返回不透明部分占整张图的比例范围，原点在左上。
    public static func opaqueBounds(of image: CGImage, threshold: UInt8 = 250) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return whole }
        let scale = min(1, 480 / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return whole }
        // 看中线就够：圆角只缺四个角，阴影在四条边外侧。
        let middleRow = (height / 2) * width, middleColumn = width / 2
        guard let left = (0..<width).first(where: { alpha[middleRow + $0] >= threshold }),
              let right = (0..<width).last(where: { alpha[middleRow + $0] >= threshold }),
              let top = (0..<height).first(where: { alpha[$0 * width + middleColumn] >= threshold }),
              let bottom = (0..<height).last(where: { alpha[$0 * width + middleColumn] >= threshold }), right > left, bottom > top
        else { return whole }
        if left <= 1, top <= 1, right >= width - 2, bottom >= height - 2 { return whole }
        return CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height),
                      width: Double(right - left + 1) / Double(width), height: Double(bottom - top + 1) / Double(height))
    }

    public static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }
}
