import Foundation

public enum Grouping {
    /// 挨着的短内容两两叠成一列。`isShort` 从新到旧，`breaks` 里的位置前面要断开（隔了一天）。
    ///
    /// 从旧的一头开始配对：新来一件时，已经配好的不会跟着换搭档，整排不会重新洗牌。落单的总是最新那件。
    public static func columns(_ isShort: [Bool], breaks: Set<Int> = []) -> [[Int]] {
        var result: [[Int]] = [], index = 0
        while index < isShort.count {
            guard isShort[index] else { result.append([index]); index += 1; continue }
            var end = index + 1
            while end < isShort.count, isShort[end], !breaks.contains(end) { end += 1 }
            if (end - index) % 2 == 1 { result.append([index]); index += 1 }
            while index < end { result.append([index, index + 1]); index += 2 }
        }
        return result
    }

    /// 同一来源、同样大小、相隔不超过两分钟的截图收成一册。
    public static func group(_ clips: [Clip], window: TimeInterval = 120) -> [[Clip]] {
        clips.reduce(into: [[Clip]]()) { groups, clip in
            if let previous = groups.last?.last, clip.isScreenshot, previous.isScreenshot, let size = clip.pixelSize, size == previous.pixelSize,
               size.height <= size.width * 3, abs(previous.createdAt.timeIntervalSince(clip.createdAt)) <= window {
                groups[groups.count - 1].append(clip)
            } else {
                groups.append([clip])
            }
        }
    }

    /// 一册里各张的目录：取每张识别文字中别张没有的第一行；没有就用时间。
    public static func contents(of clips: [Clip], time: (Date) -> String) -> [String] {
        let lines = clips.map { ($0.recognizedText ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 } }
        return clips.indices.map { index in
            let others = Set(lines.indices.filter { $0 != index }.flatMap { lines[$0] })
            guard let own = lines[index].first(where: { !others.contains($0) }) else { return time(clips[index].createdAt) }
            return own.count > 12 ? own.prefix(11) + "…" : own
        }
    }
}

/// 时间怎么写：越近越模糊，越远越具体。
public struct TimeWords: Sendable {
    public var now: Date
    public var calendar: Calendar

    public init(now: Date = .now, calendar: Calendar = .current) {
        self.now = now
        self.calendar = calendar
    }

    public func short(_ date: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) 分钟前" }
        let clock = clock(date)
        switch days(from: date) {
        case 0: return seconds < 6 * 3_600 ? "\(Int(seconds / 3_600)) 小时前" : clock
        case 1: return "昨天 \(clock)"
        default: return "\(day(date)) \(clock)"
        }
    }

    public func clock(_ date: Date) -> String {
        DayCache.shared.clock(date, calendar: calendar)
    }

    /// 写在隔夜空白里的日期。
    public func day(_ date: Date) -> String {
        let distance = days(from: date)
        if distance == 0 { return "今天" }
        if distance == 1 { return "昨天" }
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        if distance < 7 { return "周" + ["日", "一", "二", "三", "四", "五", "六"][(parts.weekday ?? 1) - 1] }
        return "\(parts.month ?? 1)月\(parts.day ?? 1)日"
    }

    public func days(from date: Date) -> Int {
        // 夏令时那天只有 23 或 25 小时，四舍五入就对。
        let gap = DayCache.shared.start(of: now, calendar: calendar).timeIntervalSince(DayCache.shared.start(of: date, calendar: calendar))
        return Int((gap / 86_400).rounded())
    }
}

/// 日历换算一次要十几微秒，几千条就能让呼出慢下来。零点总落在一刻钟的整数倍上，所以按一刻钟记住结果。
private final class DayCache: @unchecked Sendable {
    static let shared = DayCache()
    private let lock = NSLock()
    private var zone = "", starts: [Int: Date] = [:], clocks: [Int: String] = [:]

    private func use(_ calendar: Calendar) {
        let now = calendar.timeZone.identifier
        if now != zone || starts.count > 20_000 || clocks.count > 20_000 { (zone, starts, clocks) = (now, [:], [:]) }
    }

    func start(of date: Date, calendar: Calendar) -> Date {
        lock.withLock {
            use(calendar)
            let key = Int((date.timeIntervalSince1970 / 900).rounded(.down))
            if let hit = starts[key] { return hit }
            let start = calendar.startOfDay(for: date)
            starts[key] = start
            return start
        }
    }

    func clock(_ date: Date, calendar: Calendar) -> String {
        lock.withLock {
            use(calendar)
            let key = Int((date.timeIntervalSince1970 / 60).rounded(.down))
            if let hit = clocks[key] { return hit }
            let parts = calendar.dateComponents([.hour, .minute], from: date), minute = parts.minute ?? 0
            let text = "\(parts.hour ?? 0):\(minute < 10 ? "0" : "")\(minute)"
            clocks[key] = text
            return text
        }
    }
}
