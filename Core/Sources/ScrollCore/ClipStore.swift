import CryptoKit
import Foundation
import SQLite3

public struct StoreError: Error, CustomStringConvertible {
    public var description: String
}

/// 历史记录。元数据和小块数据在 SQLite，图片原件和大块数据是目录里的文件。
public actor ClipStore {
    public nonisolated let directory: URL
    private let connection: Connection
    private static let inlineLimit = 256 * 1_024

    public init(directory: URL) throws {
        self.directory = directory
        let files = FileManager.default
        try files.createDirectory(at: directory.appending(path: "files"), withIntermediateDirectories: true)
        // 只有本人能读。
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let path = directory.appending(path: "history.sqlite").path
        connection = try Connection(path: path)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        try connection.run("PRAGMA journal_mode=WAL")
        // 删除的内容要真的从磁盘上抹掉。
        try connection.run("PRAGMA secure_delete=ON")
        try connection.run("PRAGMA foreign_keys=ON")
        try connection.run("""
            CREATE TABLE IF NOT EXISTS clip(
              id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, text TEXT NOT NULL, chars INTEGER NOT NULL,
              title TEXT, app_id TEXT, app_name TEXT NOT NULL, created_at REAL NOT NULL,
              px_w REAL, px_h REAL, rect_x REAL, rect_y REAL, rect_w REAL, rect_h REAL,
              is_shot INTEGER NOT NULL, ocr TEXT, image_file TEXT, bytes INTEGER NOT NULL, digest BLOB NOT NULL UNIQUE)
            """)
        // 早先的库没有这一列，补上就行，原有记录不动。
        if try !connection.query("PRAGMA table_info(clip)", [], { $0.text(1) }).contains("pinned_at") { try connection.run("ALTER TABLE clip ADD COLUMN pinned_at REAL") }
        try connection.run("CREATE INDEX IF NOT EXISTS clip_time ON clip(created_at DESC)")
        try connection.run("""
            CREATE TABLE IF NOT EXISTS payload(
              clip_id INTEGER NOT NULL REFERENCES clip(id) ON DELETE CASCADE,
              item INTEGER NOT NULL, type TEXT NOT NULL, data BLOB, file TEXT)
            """)
        try connection.run("CREATE INDEX IF NOT EXISTS payload_clip ON payload(clip_id)")
    }

    public nonisolated func url(forFile name: String) -> URL { directory.appending(path: "files").appending(path: name) }

    // MARK: 写

    /// 入库。内容和以前某件完全相同时，只把那一件提到最前，返回原来的编号。
    @discardableResult
    public func insert(_ capture: Capture) throws -> Clip {
        var clip = capture.clip
        clip.byteCount = capture.payloads.reduce(capture.image?.data.count ?? 0) { $0 + $1.data.count }
        let digest = Self.digest(of: capture)
        let existing = try connection.query("SELECT id FROM clip WHERE digest=?", [.blob(digest)], { $0.int(0) }).first
        var written: [URL] = [], replaced: [String] = []
        do {
            try connection.run("BEGIN IMMEDIATE")
            if let existing {
                // 同一件再次复制：提到最前，并换成这一次的数据。这次可能带着上次没有的格式。
                clip.id = existing
                replaced = try connection.query("SELECT file FROM payload WHERE clip_id=? AND file IS NOT NULL", [.int(existing)]) { $0.text(0) ?? "" }
                try connection.run("DELETE FROM payload WHERE clip_id=?", [.int(existing)])
                try connection.run("UPDATE clip SET created_at=?, app_id=?, app_name=?, bytes=? WHERE id=?",
                                   [.real(clip.createdAt.timeIntervalSince1970), .optional(clip.appID), .text(clip.appName), .int(Int64(clip.byteCount)), .int(existing)])
            } else {
                if let image = capture.image {
                    let name = "\(UUID().uuidString).\(image.fileExtension)"
                    try write(image.data, to: name)
                    written.append(url(forFile: name))
                    clip.imageFile = name
                }
                let rect = clip.screenRect
                try connection.run("""
                    INSERT INTO clip(kind,text,chars,title,app_id,app_name,created_at,px_w,px_h,rect_x,rect_y,rect_w,rect_h,is_shot,ocr,image_file,bytes,digest)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    """, [
                        .text(clip.kind.rawValue), .text(clip.text), .int(Int64(clip.characterCount)), .optional(clip.title),
                        .optional(clip.appID), .text(clip.appName), .real(clip.createdAt.timeIntervalSince1970),
                        .optional(clip.pixelSize?.width), .optional(clip.pixelSize?.height),
                        .optional(rect?.minX), .optional(rect?.minY), .optional(rect?.width), .optional(rect?.height),
                        .int(clip.isScreenshot ? 1 : 0), .optional(clip.recognizedText), .optional(clip.imageFile),
                        .int(Int64(clip.byteCount)), .blob(digest),
                    ])
                clip.id = connection.lastInsertID
            }
            for payload in capture.payloads {
                var inline: Value = .blob(payload.data), file: Value = .null
                if payload.data.count > Self.inlineLimit {
                    let name = "\(UUID().uuidString).data"
                    try write(payload.data, to: name)
                    written.append(url(forFile: name))
                    (inline, file) = (.null, .text(name))
                }
                try connection.run("INSERT INTO payload(clip_id,item,type,data,file) VALUES(?,?,?,?,?)",
                                   [.int(clip.id), .int(Int64(payload.item)), .text(payload.type), inline, file])
            }
            try connection.run("COMMIT")
        } catch {
            try? connection.run("ROLLBACK")
            written.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
        for name in replaced where !name.isEmpty { try? FileManager.default.removeItem(at: url(forFile: name)) }
        return existing == nil ? clip : try self.clip(id: clip.id) ?? clip
    }

    public func setRecognizedText(_ text: String, for id: Int64) throws {
        try connection.run("UPDATE clip SET ocr=? WHERE id=?", [.text(text), .int(id)])
    }

    /// 固定到“常用”，或者取消（`date` 为空）。
    public func setPinned(_ date: Date?, for id: Int64) throws {
        try connection.run("UPDATE clip SET pinned_at=? WHERE id=?", [date.map { .real($0.timeIntervalSince1970) } ?? .null, .int(id)])
    }

    /// 固定的，先固定的在前。位置不随使用变化，用熟了闭着眼也能按到。
    public func pinned() throws -> [Clip] {
        try connection.query("SELECT \(Self.columns) FROM clip WHERE pinned_at IS NOT NULL ORDER BY pinned_at, id", [], Self.decode)
    }

    /// 给复制的文件存一张预览。系统截图的文件顺便记下它当初的位置。
    public func setPreview(_ data: Data, fileExtension: String, pixelSize: CGSize, screenRect: CGRect?, isScreenshot: Bool, for id: Int64) throws -> Clip? {
        guard let clip = try clip(id: id), clip.imageFile == nil else { return nil }
        let name = "\(UUID().uuidString).\(fileExtension)"
        try write(data, to: name)
        try connection.run("UPDATE clip SET image_file=?, px_w=?, px_h=?, rect_x=?, rect_y=?, rect_w=?, rect_h=?, is_shot=? WHERE id=?",
                           [.text(name), .optional(pixelSize.width), .optional(pixelSize.height), .optional(screenRect?.minX), .optional(screenRect?.minY), .optional(screenRect?.width), .optional(screenRect?.height), .int(isScreenshot ? 1 : 0), .int(id)])
        return try self.clip(id: id)
    }

    public func delete(_ ids: [Int64]) throws {
        for id in ids {
            let names = try connection.query("""
                SELECT image_file FROM clip WHERE id=?1 AND image_file IS NOT NULL
                UNION ALL SELECT file FROM payload WHERE clip_id=?1 AND file IS NOT NULL
                """, [.int(id)]) { $0.text(0) ?? "" }
            try connection.run("DELETE FROM clip WHERE id=?", [.int(id)])
            for name in names where !name.isEmpty { try? FileManager.default.removeItem(at: url(forFile: name)) }
        }
        // 预写日志里也不留副本。
        try connection.run("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    public func deleteAll() throws {
        try delete(try connection.query("SELECT id FROM clip") { $0.int(0) })
        try connection.run("VACUUM")
    }

    /// 删掉早于 `date` 的记录，返回删了多少件。固定的留着。
    @discardableResult
    public func prune(before date: Date) throws -> Int {
        let ids = try connection.query("SELECT id FROM clip WHERE created_at<? AND pinned_at IS NULL", [.real(date.timeIntervalSince1970)]) { $0.int(0) }
        if !ids.isEmpty { try delete(ids) }
        return ids.count
    }

    /// 图片一共占了多少。文字再多也占不了什么地方，不算。
    public func pictureBytes() throws -> Int { Int(try connection.query("SELECT ifnull(sum(bytes),0) FROM clip WHERE kind='image'") { $0.int(0) }.first ?? 0) }

    /// 图片超过 `limit` 字节时，从最旧的图片开始删，直到放得下。最新的一张和固定的总会留着。返回删了多少张。
    @discardableResult
    public func trimPictures(to limit: Int) throws -> Int {
        guard limit > 0, try pictureBytes() > limit else { return 0 }
        var total = Int(try connection.query("SELECT ifnull(sum(bytes),0) FROM clip WHERE kind='image' AND pinned_at IS NOT NULL") { $0.int(0) }.first ?? 0), extra: [Int64] = []
        for (order, row) in try connection.query("SELECT id,bytes FROM clip WHERE kind='image' AND pinned_at IS NULL ORDER BY created_at DESC, id DESC", [], { ($0.int(0), Int($0.int(1))) }).enumerated() {
            total += row.1
            if order > 0, total > limit { extra.append(row.0) }
        }
        try delete(extra)
        return extra.count
    }

    // MARK: 读

    public func count() throws -> Int { Int(try connection.query("SELECT count(*) FROM clip") { $0.int(0) }.first ?? 0) }

    public func clip(id: Int64) throws -> Clip? {
        try connection.query("SELECT \(Self.columns) FROM clip WHERE id=?", [.int(id)], Self.decode).first
    }

    /// 从新到旧。`query` 在原文、标题、图中文字、应用名里做子串匹配，始终按时间排序。
    public func clips(matching query: String = "", limit: Int = 400, offset: Int = 0) throws -> [Clip] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var conditions: [String] = [], values: [Value] = []
        for term in terms {
            let escaped = term.replacing("\\", with: "\\\\").replacing("%", with: "\\%").replacing("_", with: "\\_")
            var alternatives = ["text", "ifnull(title,'')", "ifnull(ocr,'')", "app_name"].map { "\($0) LIKE ? ESCAPE '\\'" }
            values += Array(repeating: .text("%\(escaped)%"), count: alternatives.count)
            if let word = Self.kindWords[term.lowercased()] { alternatives.append(word) }
            conditions.append("(\(alternatives.joined(separator: " OR ")))")
        }
        let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        values += [.int(Int64(limit)), .int(Int64(offset))]
        return try connection.query("SELECT \(Self.columns) FROM clip \(filter) ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?", values, Self.decode)
    }

    public func payloads(for id: Int64) throws -> [Payload] {
        try connection.query("SELECT item,type,data,file FROM payload WHERE clip_id=? ORDER BY item,rowid", [.int(id)]) { row in
            let data: Data
            if let name = row.text(3) { data = try Data(contentsOf: self.url(forFile: name)) } else { data = row.blob(2) }
            return Payload(item: Int(row.int(0)), type: row.text(1) ?? "", data: data)
        }
    }

    /// 打“截图”“链接”这类词就能筛出那一类。
    private static let kindWords: [String: String] = [
        "截图": "is_shot=1", "截屏": "is_shot=1", "图片": "kind='image'", "照片": "kind='image'", "链接": "kind='link'",
        "网址": "kind='link'", "代码": "kind IN ('code','json')", "json": "kind='json'", "颜色": "kind='color'",
        "文件": "kind='file'", "文字": "kind='text'", "常用": "pinned_at IS NOT NULL", "固定": "pinned_at IS NOT NULL",
    ]

    private static let columns = "id,kind,substr(text,1,\(Clip.previewLimit)),chars,title,app_id,app_name,created_at,px_w,px_h,rect_x,rect_y,rect_w,rect_h,is_shot,ocr,image_file,bytes,pinned_at"

    private static func decode(_ row: Row) -> Clip {
        var rect: CGRect?
        if let x = row.real(10), let y = row.real(11), let w = row.real(12), let h = row.real(13) { rect = CGRect(x: x, y: y, width: w, height: h) }
        var size: CGSize?
        if let w = row.real(8), let h = row.real(9) { size = CGSize(width: w, height: h) }
        return Clip(
            id: row.int(0), kind: Clip.Kind(rawValue: row.text(1) ?? "") ?? .text, text: row.text(2) ?? "", characterCount: Int(row.int(3)),
            title: row.text(4), appID: row.text(5), appName: row.text(6) ?? "", createdAt: Date(timeIntervalSince1970: row.real(7) ?? 0),
            pixelSize: size, screenRect: rect, isScreenshot: row.int(14) == 1, recognizedText: row.text(15), imageFile: row.text(16), byteCount: Int(row.int(17)), pinnedAt: row.real(18).map(Date.init(timeIntervalSince1970:)))
    }

    private func write(_ data: Data, to name: String) throws {
        let url = url(forFile: name)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// 两件算不算“同一件”。只要取走后贴出来的东西可能不同，摘要就必须不同。
    static func digest(of capture: Capture) -> Data {
        var hash = SHA256()
        func add(_ label: String, _ data: Data) {
            hash.update(data: Data("\(label):\(data.count):".utf8))
            hash.update(data: data)
        }
        let files = capture.payloads.filter { $0.type == "public.file-url" }, texts = capture.payloads.filter { $0.type == "public.utf8-plain-text" }
        if let image = capture.image {
            add("image", image.data)
            // 一次复制多张图时，其余几张在 payloads 里。
            for payload in capture.payloads where PasteboardReader.imageTypes.contains(payload.type) { add("\(payload.item)", payload.data) }
        } else if !files.isEmpty {
            // 访达附带的纯文本只是文件名，不同文件夹里的同名文件不能混为一谈。
            for file in files { add("file", file.data) }
        } else if !texts.isEmpty {
            // 同一句话从不同应用复制，附带的富文本不同，但在用户眼里是同一件。
            for text in texts { add("text\(text.item)", text.data) }
            // 夹着附件的富文本，纯文本里只有一个占位符，得把其余数据也算上。
            if texts.contains(where: { String(decoding: $0.data, as: UTF8.self).contains("\u{FFFC}") }) { capture.payloads.forEach { add($0.type, $0.data) } }
        } else {
            for payload in capture.payloads { add("\(payload.item)\(payload.type)", payload.data) }
        }
        return Data(hash.finalize())
    }
}

// MARK: - SQLite

enum Value {
    case null, int(Int64), real(Double), text(String), blob(Data)
    static func optional(_ text: String?) -> Value { text.map(Value.text) ?? .null }
    static func optional(_ number: CGFloat?) -> Value { number.map { .real(Double($0)) } ?? .null }
}

struct Row {
    let statement: OpaquePointer
    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(statement, i) == SQLITE_NULL }
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
    func real(_ i: Int32) -> Double? { isNull(i) ? nil : sqlite3_column_double(statement, i) }
    func text(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
    func blob(_ i: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, i) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, i)))
    }
}

/// 只在 `ClipStore` 这个 actor 里使用。
final class Connection: @unchecked Sendable {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(handle, 2_000)
    }

    deinit { sqlite3_close_v2(handle) }

    var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    func run(_ sql: String, _ values: [Value] = []) throws { _ = try query(sql, values) { _ in } }

    func query<T>(_ sql: String, _ values: [Value] = [], _ decode: (Row) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure(sql) }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .null: sqlite3_bind_null(statement, index)
            case .int(let number): sqlite3_bind_int64(statement, index, number)
            case .real(let number): sqlite3_bind_double(statement, index, number)
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .blob(let data): _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), Self.transient) }
            }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try decode(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw failure(sql)
            }
        }
    }

    private func failure(_ sql: String = "") -> StoreError {
        StoreError(description: "SQLite: \(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开")  \(sql.prefix(80))")
    }
}
