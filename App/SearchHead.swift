import AppKit
import ScrollCore

/// 卷首。平时不存在；一打字，搜索词就以大字立在长卷最前面，和内容站在同一条线上。
@MainActor
final class SearchHead: FlippedView {
    let field = QueryField()
    private let glass = NSImageView(), count = NSTextField(labelWithString: "")
    private var theme = Theme.light

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        for view in [field, glass, count] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    var wantedWidth: CGFloat {
        let text = field.shownText as NSString
        return min(max(ceil(text.size(withAttributes: [.font: field.font!]).width) + 36 + 44, 132), 440)
    }

    func apply(_ theme: Theme) {
        self.theme = theme
        let ink = NSColor(cgColor: Palette.color(theme.plain.ink))!, soft = NSColor(cgColor: Palette.color(theme.plain.soft))!
        field.textColor = ink
        field.caretColor = ink
        glass.contentTintColor = soft
        count.textColor = soft
    }

    func clear() {
        field.stringValue = ""
        field.currentEditor()?.string = ""
        setCount("")
    }

    func setCount(_ text: String) {
        count.stringValue = text
        count.sizeToFit()
    }

    func place(ground: CGFloat, width: CGFloat, height: CGFloat) {
        frame = CGRect(x: 0, y: 0, width: max(width, 1), height: height)
        let shown = width > 0
        // 透明但不隐藏：隐藏的视图拿不到键盘，第一个字就会丢。
        for view in [field, glass, count] { view.alphaValue = shown ? 1 : 0 }
        let fieldHeight: CGFloat = 46
        field.frame = CGRect(x: 34, y: ground - fieldHeight + field.baselineOffsetFromBottom - 3, width: max(width - 44, 160), height: fieldHeight)
        glass.frame = CGRect(x: 36, y: ground + 17, width: 18, height: 18)
        count.setFrameOrigin(CGPoint(x: 59, y: ground + 18))
    }
}

/// 一直是第一响应者。方向键、回车、空格归长卷，其余归输入法。
@MainActor
final class QueryField: NSTextField, NSTextFieldDelegate {
    weak var surface: (any HistorySurface)?
    var caretColor = NSColor.labelColor
    var onEscape: (() -> Void)?
    private lazy var editor: QueryEditor = {
        let editor = QueryEditor()
        editor.isFieldEditor = true
        editor.owner = self
        return editor
    }()

    init() {
        super.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        font = NSFont(name: "STSongti-SC-Regular", size: 30) ?? .systemFont(ofSize: 30)
        delegate = self
        setAccessibilityLabel("搜索")
    }

    required init?(coder: NSCoder) { fatalError() }

    func fieldEditor() -> NSTextView {
        editor.insertionPointColor = caretColor
        return editor
    }

    /// 含正在组的拼音。
    var shownText: String { currentEditor()?.string ?? stringValue }
    var isComposing: Bool { (currentEditor() as? NSTextView)?.hasMarkedText() ?? false }

    fileprivate func changed() { surface?.queryChanged(shownText, composing: isComposing) }

    func controlTextDidChange(_ notification: Notification) { changed() }

    fileprivate func handles(space: String) -> Bool {
        // 归位时不管有没有搜索词，空格都是“收回”。
        guard surface?.isHidden == true || (shownText.isEmpty && !isComposing) else { return false }
        surface?.space()
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText(), let board = surface else { return false }
        // 截图归位时卷面是藏起来的，只认收回、取走和关闭。
        if board.isHidden, selector != #selector(cancelOperation(_:)), selector != #selector(insertNewline(_:)) { return true }
        board.hidePill()
        let flags = NSApp.currentEvent?.modifierFlags ?? [], empty = textView.string.isEmpty
        switch selector {
        case #selector(moveLeft(_:)): board.step(-1)
        case #selector(moveRight(_:)): board.step(1)
        case #selector(moveUp(_:)): board.stepLine(-1)
        case #selector(moveDown(_:)): board.stepLine(1)
        case #selector(moveToBeginningOfLine(_:)), #selector(moveToLeftEndOfLine(_:)), #selector(scrollToBeginningOfDocument(_:)): board.selectEdge(last: false)
        case #selector(moveToEndOfLine(_:)), #selector(moveToRightEndOfLine(_:)), #selector(scrollToEndOfDocument(_:)): board.selectEdge(last: true)
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)): board.take(plainText: flags.contains(.shift))
        case #selector(cancelOperation(_:)): onEscape?()
        case #selector(deleteToBeginningOfLine(_:)) where empty: board.deleteSelected()
        case #selector(deleteForward(_:)) where empty: board.deleteSelected()
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)): break
        default: return false
        }
        return true
    }
}

/// 输入框的编辑器。组字期间系统不发“文字变了”的通知，所以在这里自己报。
final class QueryEditor: NSTextView {
    weak var owner: QueryField?

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if text == " " || text == "\u{3000}", owner?.handles(space: text) == true { return }
        if owner?.surface?.isHidden == true { return }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        // 归位时不接受组字，不然拼音会卡在看不见的地方，空格和 Esc 都被输入法拿走。
        if owner?.surface?.isHidden == true { inputContext?.discardMarkedText(); return }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        owner?.changed()
    }

    override func unmarkText() {
        super.unmarkText()
        owner?.changed()
    }
}

/// 动鼠标时才出现的一枚玻璃控件：一天、一行、一件。
@MainActor
final class StagePill: NSGlassEffectView {
    var onPick: ((Stage) -> Void)?
    private let titles = ["一天", "一行", "一件"]
    private var labels: [NSTextField] = []
    private let holder = FlippedView()
    private let cellWidth: CGFloat = 46, height: CGFloat = 30

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 46 * 3 + 12, height: 30))
        cornerRadius = 15
        for title in titles {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.alignment = .center
            holder.addSubview(label)
            labels.append(label)
        }
        contentView = holder
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func place(in bounds: CGRect, stage: Stage) {
        let size = CGSize(width: cellWidth * 3 + 12, height: height)
        frame = CGRect(x: bounds.width - size.width - 12, y: bounds.height - size.height - 11, width: size.width, height: size.height)
        holder.frame = CGRect(origin: .zero, size: size)
        for (index, label) in labels.enumerated() {
            label.frame = CGRect(x: 6 + CGFloat(index) * cellWidth, y: 7, width: cellWidth, height: 16)
            label.font = .systemFont(ofSize: 12, weight: index == stage.rawValue ? .bold : .regular)
            label.textColor = .labelColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if let stage = Stage(rawValue: min(max(Int((x - 6) / cellWidth), 0), 2)) { onPick?(stage) }
    }
}

/// 竖排的日期，数字写成汉字：“十二月二十日”。
enum VerticalText {
    static func image(_ text: String, color: CGColor, scale: CGFloat) -> (CGImage, CGSize)? {
        let characters = Array(numerals(text)), size: CGFloat = 15, leading: CGFloat = 19
        let bounds = CGSize(width: 20, height: CGFloat(characters.count) * leading + 4)
        guard let font = NSFont(name: "STSongti-SC-Regular", size: size),
              let context = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        for (row, character) in characters.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(character), attributes: [.font: font, .foregroundColor: NSColor(cgColor: color)!]))
            context.textPosition = CGPoint(x: (bounds.width - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y: bounds.height - CGFloat(row) * leading - size)
            CTLineDraw(line, context)
        }
        return context.makeImage().map { ($0, bounds) }
    }

    static func numerals(_ text: String) -> String {
        text.replacing(/\d+/) { match in
            let value = Int(match.output) ?? 0, digits = Array("零一二三四五六七八九").map(String.init)
            guard value < 100 else { return String(match.output).compactMap { $0.wholeNumberValue.map { digits[$0] } }.joined() }
            let tens = value / 10, ones = value % 10
            return (tens == 0 ? "" : (tens == 1 ? "" : digits[tens]) + "十") + (ones == 0 && tens > 0 ? "" : digits[ones])
        }
    }
}
