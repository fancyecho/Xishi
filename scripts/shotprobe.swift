// 给 shottest.sh 用：盯着测试实例的历史条数、私有剪贴板和窗口，记下各自发生在第几毫秒。
import AppKit
import SQLite3
let pid = Int(CommandLine.arguments[1])!, path = CommandLine.arguments[2], limit = Double(CommandLine.arguments[3])!
let start = Date(), board = NSPasteboard(name: .init("xishi-isolated")), count = board.changeCount
var said: Set<String> = [], left: Date?
func say(_ what: String) { if said.insert(what).inserted { print(what, String(format: "%.0f 毫秒", Date().timeIntervalSince(start) * 1000)) } }
func shots() -> Int {
    var db: OpaquePointer?, query: OpaquePointer?
    defer { sqlite3_finalize(query); sqlite3_close(db) }
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, sqlite3_prepare_v2(db, "SELECT count(*) FROM clip WHERE is_shot = 1", -1, &query, nil) == SQLITE_OK, sqlite3_step(query) == SQLITE_ROW else { return 0 }
    return Int(sqlite3_column_int(query, 0))
}
let had = Set(try! FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Desktop"))
while Date().timeIntervalSince(start) < limit {
    if let now = try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Desktop"), now.contains(where: { !had.contains($0) && !$0.hasPrefix(".") }) { say("文件落盘") }
    if shots() > 0 { say("收到") }
    if board.changeCount != count, board.types?.contains(.png) == true { say("拷贝") }
    let windows = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0[kCGWindowOwnerPID as String] as? Int == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) == Int(NSWindow.Level.statusBar.rawValue) }
    let small = windows.contains { ((($0[kCGWindowBounds as String] as? [String: Any])?["Width"]) as? Double ?? 9_999) < 400 && ((($0[kCGWindowBounds as String] as? [String: Any])?["Height"]) as? Double ?? 0) > 60 }
    if small { say("卡片出现") } else if said.contains("卡片出现") { say("卡片离开") }
    usleep(8_000)
}
