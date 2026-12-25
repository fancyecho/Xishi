import AppKit
import Foundation
import Testing
@testable import ScrollCore

/// 把各种内容排在一条地平线上出图，用眼睛验收。设置 SHEET_DIR 才会运行。
struct TypesetSheetTests {
    static let samples: [(Clip.Kind, String)] = [
        (.text, "张伟"), (.text, "从这个路口进去，左手第二个门"), (.text, "上海市长宁区长宁路 1018 号 3 楼"), (.text, "2026-12-24"),
        (.text, "482 913"), (.text, "git rebase --continue"), (.text, "studio@example.com"),
        (.text, "雨停之后雾从谷底往上升，十分钟就能把整条山脊吞掉。带一件防风的外套，比带伞有用。茶室只有六张桌子，老板不接受预订，去得早就有靠窗的位置。回程可以走东边的旧道，石阶滑，但能看到整片梯田。"),
        (.text, "The best interface is the one you stop noticing by Thursday."),
        (.text, "Please confirm the trim size and bleed by Friday. The printer closes on the 31st and will not take changes after that."),
        (.text, "/Users/demo/Library/Developer/Xcode/DerivedData/build-29af/Products/Release/scroll.app"),
        (.text, "顺丰快递 SF1392847561029"), (.text, "好，那就周四下午三点，会议室换到 B12"), (.text, "谢谢！"), (.text, "ok"),
        (.code, "func ingest(_ item: CapturedItem) async throws {\n    guard !item.isConcealed else { return }\n    let digest = SHA256.hash(data: item.payload)\n    if try await touch(digest) { return }\n    try await database.write { db in\n        try item.insert(db)\n    }\n    await thumbnails.prepare(item)\n}"),
        (.json, "{\"order\":\"A-20931\",\"status\":\"paid\",\"amount\":1284.5,\"items\":[{\"sku\":\"TF-01\",\"qty\":2},{\"sku\":\"PR-88\",\"qty\":1}],\"ship\":{\"city\":\"杭州\",\"eta\":\"2026-12-27\"}}"),
        (.link, "https://developer.apple.com/design/human-interface-guidelines/materials"),
        (.link, "https://www.kunsthallebasel.ch/en/exhibitions/"),
        (.file, "春季展览_观众须知_终稿.pdf"),
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SHEET_DIR"] != nil))
    func sheet() throws {
        let palette = Palette(surface: 0xD6E2E4, ink: 0x0F2127, soft: 0x40555C)
        let width = 1470.0, rowHeight = 300.0, rows = 5.0, scale = 2.0
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: Int(width * scale), height: Int(rowHeight * rows * scale), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(Palette.color(palette.surface))
        context.fill(CGRect(x: 0, y: 0, width: width, height: rowHeight * rows))
        var x = 40.0, ground = rowHeight * rows - 262
        for (kind, text) in Self.samples {
            let set = try #require(Typesetter.row(Clip(kind: kind, text: text)))
            if x + set.width > width - 20 { x = 40; ground -= rowHeight }
            let image = try #require(set.image(scale: scale, palette: palette, query: "周四"))
            context.draw(image, in: CGRect(x: x - Typeset.bleed.left, y: ground - Typeset.bleed.bottom, width: Double(image.width) / scale, height: Double(image.height) / scale))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.35))
            context.fill(CGRect(x: x, y: ground, width: set.width, height: 0.5))
            x += set.width + 56
        }
        let directory = URL(filePath: ProcessInfo.processInfo.environment["SHEET_DIR"]!)
        try #require(ImageFile.png(context.makeImage()!)).write(to: directory.appending(path: "typeset.png"))
    }
}
