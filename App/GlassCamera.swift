import AppKit
import Metal
import QuartzCore
import ScrollCore

/// 离屏拍下带系统玻璃的画面。普通的图层渲染画不出玻璃，交给本地合成器就可以，不用录屏权限。只给演示出图用。
@MainActor
enum GlassCamera {
    static func shoot(_ view: NSView, in window: NSWindow, over desktop: CGImage?, size: CGSize, scale: CGFloat = 2) throws -> CGImage? {
        guard let layer = view.layer, let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let back = CALayer()
        back.frame = CGRect(origin: .zero, size: size)
        back.contents = desktop
        layer.insertSublayer(back, at: 0)
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let renderer = CARenderer(mtlTexture: texture, options: nil), host = CALayer()
        window.contentView = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.anchorPoint = .zero
        host.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        layer.anchorPoint = .zero
        layer.position = .zero
        layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        host.addSublayer(layer)
        renderer.layer = host
        renderer.bounds = host.bounds
        CATransaction.commit()
        CATransaction.flush()
        for _ in 0..<3 {
            renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let fence = queue.makeCommandBuffer()
        fence?.commit()
        fence?.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // 纹理是从下往上存的，逐行倒过来。
        var upright = [UInt8](repeating: 0, count: pixels.count)
        for row in 0..<height { upright.replaceSubrange(row * width * 4..<(row + 1) * width * 4, with: pixels[(height - 1 - row) * width * 4..<(height - row) * width * 4]) }
        guard let provider = CGDataProvider(data: Data(upright) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
