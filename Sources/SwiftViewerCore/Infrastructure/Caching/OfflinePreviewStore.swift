import AppKit
import ImageIO
import SQLite3

/// カタログのオフライン表示用。サムネイルも同じ HEIC データから生成する。
final class OfflinePreviewStore: @unchecked Sendable {
    private let db: OpaquePointer
    private let lock = NSLock()
    private let thumbnails = NSCache<NSUUID, CachedThumbnail>()
    private var mutationCount: UInt64 = 0

    private final class CachedThumbnail {
        let edge: Int
        let image: NSImage

        init(edge: Int, image: NSImage) {
            self.edge = edge
            self.image = image
        }
    }
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func databaseURL(in catalogDirectory: URL) -> URL {
        catalogDirectory.appendingPathComponent("OfflinePreviews.sqlite", isDirectory: false)
    }

    init?(catalogDirectory: URL, createIfNeeded: Bool = false) {
        let url = Self.databaseURL(in: catalogDirectory)
        if createIfNeeded {
            do {
                try FileManager.default.createDirectory(at: catalogDirectory, withIntermediateDirectories: true)
            } catch {
                Logger.shared.log("OfflinePreviewStore: cannot create \(catalogDirectory.path): \(error)")
                return nil
            }
        } else if !FileManager.default.fileExists(atPath: url.path) {
            return nil
        }

        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (createIfNeeded ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            Logger.shared.log("OfflinePreviewStore: cannot open \(url.path): \(message)")
            sqlite3_close(connection)
            return nil
        }
        sqlite3_busy_timeout(connection, 5000)
        if createIfNeeded {
            let setup = """
                PRAGMA page_size=4096;
                CREATE TABLE IF NOT EXISTS previews (
                    id TEXT PRIMARY KEY NOT NULL,
                    payload BLOB NOT NULL
                );
                """
            guard sqlite3_exec(connection, setup, nil, nil, nil) == SQLITE_OK else {
                Logger.shared.log("OfflinePreviewStore: cannot create table: \(String(cString: sqlite3_errmsg(connection)))")
                sqlite3_close(connection)
                return nil
            }
        }
        db = connection
        thumbnails.countLimit = 500
        thumbnails.totalCostLimit = 100 * 1024 * 1024
    }

    deinit {
        sqlite3_close(db)
    }

    func contains(_ id: UUID) -> Bool {
        lock.withLock {
            do {
                return try withStatement("SELECT 1 FROM previews WHERE id=?", id: id) {
                    let result = sqlite3_step($0)
                    if result != SQLITE_ROW, result != SQLITE_DONE { logStepFailure(result) }
                    return result == SQLITE_ROW
                }
            } catch {
                Logger.shared.log("OfflinePreviewStore: lookup failed: \(error)")
                return false
            }
        }
    }

    /// 「データが無い」と DB の異常（ロック中・破損など）を区別できるよう、異常は記録する。
    private func logStepFailure(_ result: Int32) {
        Logger.shared.log("OfflinePreviewStore: sqlite error \(result): \(String(cString: sqlite3_errmsg(db)))")
    }

    func save(_ preview: CGImage, for id: UUID, maxEdge: Int = OfflinePreviewHEICEncoder.defaultMaxEdge) throws {
        let payload = try OfflinePreviewHEICEncoder.encode(preview, maxEdge: maxEdge)
        try Task.checkCancellation()
        try lock.withLock {
            try withStatement("""
                INSERT INTO previews (id, payload) VALUES (?, ?)
                ON CONFLICT (id) DO UPDATE SET payload=excluded.payload
                """, id: id) { statement in
                let result = payload.withUnsafeBytes {
                    sqlite3_bind_blob64(statement, 2, $0.baseAddress, UInt64($0.count), Self.transient)
                }
                guard result == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
                    throw databaseError()
                }
            }
            invalidateThumbnail(for: id)
        }
    }

    func thumbnail(for id: UUID, maxEdge: Int) -> NSImage? {
        let (cached, revision) = lock.withLock { (thumbnails.object(forKey: id as NSUUID), mutationCount) }
        if let cached, cached.edge == maxEdge { return cached.image }
        guard let image = image(for: id, maxEdge: maxEdge) else { return nil }
        lock.withLock {
            if revision == mutationCount {
                let cost = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh * 8 } ?? 0
                thumbnails.setObject(CachedThumbnail(edge: maxEdge, image: image), forKey: id as NSUUID, cost: cost)
            }
        }
        return image
    }

    func clearThumbnails() { thumbnails.removeAllObjects() }

    private func invalidateThumbnail(for id: UUID) {
        mutationCount &+= 1
        thumbnails.removeObject(forKey: id as NSUUID)
    }

    func image(for id: UUID, maxEdge: Int? = nil) -> NSImage? {
        guard let payload = payload(for: id),
              let source = CGImageSourceCreateWithData(payload as CFData, nil) else { return nil }

        var options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ]
        let decoded: CGImage?
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let sourceEdge = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                             properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        if let maxEdge, maxEdge > 0, maxEdge < sourceEdge {
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            options[kCGImageSourceThumbnailMaxPixelSize] = maxEdge
            decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            decoded = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        }
        guard let decoded else { return nil }
        let size = NSSize(width: decoded.width, height: decoded.height)
        return NSImage(cgImage: decoded, size: size)
    }

    func delete(for id: UUID) {
        lock.withLock {
            _ = try? withStatement("DELETE FROM previews WHERE id=?", id: id) { sqlite3_step($0) }
            invalidateThumbnail(for: id)
        }
    }

    /// まとめて削除する（1 トランザクション）。1 件ずつの自動コミットは件数分の同期書き込みになる。
    /// 件数が多いと時間がかかるので、メインスレッドの外で呼ぶ。
    func delete(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        lock.withLock {
            do {
                guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw databaseError() }
                for id in ids {
                    try withStatement("DELETE FROM previews WHERE id=?", id: id) { statement in
                        guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
                    }
                }
                guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw databaseError() }
                for id in ids { invalidateThumbnail(for: id) }
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                Logger.shared.log("OfflinePreviewStore: batch delete failed: \(error)")
            }
        }
    }

    func removeOrphans(validIDs: () throws -> Set<UUID>) throws {
        try lock.withLock {
            guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw databaseError() }
            do {
                // 保存を止めた状態でカタログを読み、直前の取り込み分を誤って消さない。
                let validIDs = try validIDs()
                let orphans = try withStatement("SELECT id FROM previews") { statement in
                    var ids: [UUID] = []
                    var result = sqlite3_step(statement)
                    while result == SQLITE_ROW {
                        if let value = sqlite3_column_text(statement, 0),
                           let id = UUID(uuidString: String(cString: value)), !validIDs.contains(id) {
                            ids.append(id)
                        }
                        result = sqlite3_step(statement)
                    }
                    guard result == SQLITE_DONE else { throw databaseError() }
                    return ids
                }
                for id in orphans {
                    try withStatement("DELETE FROM previews WHERE id=?", id: id) { statement in
                        guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
                    }
                }
                guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw databaseError() }
                for id in orphans { invalidateThumbnail(for: id) }
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }
    }

    private func payload(for id: UUID) -> Data? {
        lock.withLock {
            try? withStatement("SELECT payload FROM previews WHERE id=?", id: id) { statement in
                let result = sqlite3_step(statement)
                if result != SQLITE_ROW, result != SQLITE_DONE { logStepFailure(result) }
                guard result == SQLITE_ROW,
                      let bytes = sqlite3_column_blob(statement, 0) else { return nil }
                return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            }
        }
    }

    private func withStatement<T>(
        _ sql: String, id: UUID? = nil, operation: (OpaquePointer) throws -> T
    ) throws -> T {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw databaseError()
        }
        if let id, sqlite3_bind_text(statement, 1, id.uuidString, -1, Self.transient) != SQLITE_OK {
            throw databaseError()
        }
        return try operation(statement)
    }

    private func databaseError() -> CocoaError {
        CocoaError(.fileWriteUnknown, userInfo: [NSDebugDescriptionErrorKey: String(cString: sqlite3_errmsg(db))])
    }
}
