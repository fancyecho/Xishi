// 画 dmg 窗口的底图：和图标同一片暮色，中间一个箭头。图标名字那一带用中间调，深浅色模式下都看得清。
import AppKit

let size = CGSize(width: 600, height: 400), scale: CGFloat = 2
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = size
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let context = NSGraphicsContext.current!.cgContext
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(58, 78, 108), color(128, 134, 154), color(178, 160, 158), color(226, 184, 148)] as CFArray, locations: [0, 0.38, 0.68, 1])!
context.drawLinearGradient(sky, start: CGPoint(x: 0, y: size.height), end: .zero, options: [])
// 箭头，和图标中心同高。
context.setStrokeColor(color(255, 255, 255, 0.85))
context.setLineWidth(3)
context.setLineCap(.round)
context.setLineJoin(.round)
let y = size.height - 190
context.move(to: CGPoint(x: 274, y: y)); context.addLine(to: CGPoint(x: 326, y: y))
context.move(to: CGPoint(x: 314, y: y + 12)); context.addLine(to: CGPoint(x: 326, y: y)); context.addLine(to: CGPoint(x: 314, y: y - 12))
context.strokePath()
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: CommandLine.arguments[1]))
