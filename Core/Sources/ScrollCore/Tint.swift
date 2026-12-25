import CoreGraphics
import Foundation

/// 感知均匀的颜色：同样的明度看上去真的一样亮，换色相时不会忽明忽暗。
public struct OKLCH: Hashable, Sendable {
    public var lightness: Double, chroma: Double, hue: Double

    public init(_ lightness: Double, _ chroma: Double, _ hue: Double) {
        self.lightness = lightness
        self.chroma = chroma
        self.hue = hue
    }

    public init(red: Double, green: Double, blue: Double) {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let r = linear(red), g = linear(green), b = linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b), m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b), s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s, bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        chroma = hypot(a, bb)
        hue = (atan2(bb, a) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    public var components: (red: Double, green: Double, blue: Double) {
        let a = chroma * cos(hue * .pi / 180), b = chroma * sin(hue * .pi / 180)
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3), m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3), s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        func gamma(_ c: Double) -> Double { let v = min(max(c, 0), 1); return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        return (gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s), gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s), gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
    }

    public func color(alpha: Double = 1) -> CGColor {
        let c = components
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: alpha)
    }

    public var hex: UInt32 {
        let c = components
        return UInt32((c.red * 255).rounded()) << 16 | UInt32((c.green * 255).rounded()) << 8 | UInt32((c.blue * 255).rounded())
    }

    /// 一张图给人印象最深的颜色：越鲜艳的像素说话越算数。全灰的图彩度接近 0。
    public static func impression(of image: CGImage) -> OKLCH {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        var x = 0.0, y = 0.0, light = 0.0, weight = 0.0, total = 0.0, chroma = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 128 {
            let c = OKLCH(red: Double(pixels[i]) / 255, green: Double(pixels[i + 1]) / 255, blue: Double(pixels[i + 2]) / 255), w = c.chroma * c.chroma + 1e-6
            x += cos(c.hue * .pi / 180) * w
            y += sin(c.hue * .pi / 180) * w
            light += c.lightness * w
            chroma += c.chroma * w
            weight += w
            total += 1
        }
        guard total > 0 else { return OKLCH(0.7, 0, 0) }
        return OKLCH(light / weight, chroma / weight, (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360))
    }
}
