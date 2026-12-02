import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

/// Lightroom の通常プレビューを、書き出し時のカタログ内写真 ID から読み取る。
final class LightroomPreviewReader: @unchecked Sendable {
    struct Preview {
        let source: CGImageSource
        let orientation: CGImagePropertyOrientation
        let pixelWidth: Int
        let pixelHeight: Int
        /// JPEG に ICC がない場合に限り、カタログに記録された色空間を補う。
        let colorSpace: CGColorSpace?

        var longEdge: Int { max(pixelWidth, pixelHeight) }
    }

    private struct CacheEntry {
        let uuid: String
        let digest: String
        let orientation: CGImagePropertyOrientation?
        let profile: CGColorSpace?
        let levels: [Int]

        var stem: String { "\(uuid)-\(digest)" }
    }

    private static let maxFileBytes = 64 * 1024 * 1024
    private static let jpegMagic = Data([0xFF, 0xD8, 0xFF])
    private static let jpegEnd = Data([0xFF, 0xD9])
    private static let chunkMagic = Data("AgHg".utf8)
    private static let iccMarker = Data("ICC_PROFILE\0".utf8)
    private static let adobeRGB = CGColorSpace(name: CGColorSpace.adobeRGB1998)
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

    private let directory: URL
    private let connection: OpaquePointer
    private let lookup: OpaquePointer
    private let lookupLevels: OpaquePointer?
    private let lock = NSLock()

    init?(catalogURL: URL) {
        guard catalogURL.isFileURL, catalogURL.pathExtension.lowercased() == "lrcat" else { return nil }
        let cacheName = catalogURL.deletingPathExtension().lastPathComponent + " Previews.lrdata"
        let directory = catalogURL.deletingLastPathComponent()
            .appendingPathComponent(cacheName, isDirectory: true).resolvingSymlinksInPath()
        let index = directory.appendingPathComponent("previews.db")
        var handle: OpaquePointer?
        guard sqlite3_open_v2(index.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        guard let lookup = Self.prepare(handle, """
            SELECT e.uuid, e.digest, e.orientation, p.colorProfile FROM ImageCacheEntry e
            LEFT JOIN Pyramid p ON p.uuid = e.uuid AND p.digest = e.digest
            WHERE e.imageId = ?1
            """) ?? Self.prepare(handle, "SELECT uuid,digest,orientation,NULL FROM ImageCacheEntry WHERE imageId=?1")
        else {
            sqlite3_close(handle)
            return nil
        }

        self.directory = directory
        connection = handle
        self.lookup = lookup
        lookupLevels = Self.prepare(handle, """
            SELECT longDimension FROM PyramidLevel
            WHERE uuid=?1 AND digest=?2 ORDER BY longDimension DESC LIMIT 32
            """)
        sqlite3_busy_timeout(handle, 250)
    }

    deinit {
        sqlite3_finalize(lookupLevels)
        sqlite3_finalize(lookup)
        sqlite3_close(connection)
    }

    func preview(for imageID: Int) -> Preview? {
        guard imageID > 0, !Task.isCancelled, let entry = cacheEntry(for: imageID) else { return nil }
        let shard = directory.appendingPathComponent(String(entry.uuid.prefix(1)), isDirectory: true)
            .appendingPathComponent(String(entry.uuid.prefix(4)), isDirectory: true)
        let legacy = shard.appendingPathComponent(entry.stem + ".lrprev")
        var best = read(legacy).flatMap { bestPreview(in: $0, entry: entry) }

        // 新形式では PyramidLevel の解像度をファイル名に使う。読める最大のレベルを採用する。
        for level in entry.levels where level > (best?.longEdge ?? 0) {
            guard !Task.isCancelled else { return nil }
            let file = shard.appendingPathComponent(entry.stem + "_\(level)")
            guard let data = read(file), let preview = bestPreview(in: data, entry: entry) else { continue }
            if preview.longEdge > (best?.longEdge ?? 0) { best = preview }
            if preview.longEdge >= level { return best }
        }

        // 索引が欠落したレベルのファイルにも対応する。
        if entry.levels.isEmpty || best == nil {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: shard.path)) ?? []
            let prefix = entry.stem + "_"
            let levels = names.compactMap { name -> (Int, String)? in
                guard name.hasPrefix(prefix), let level = Int(name.dropFirst(prefix.count)), level > 0 else { return nil }
                return (level, name)
            }.sorted { $0.0 > $1.0 }
            for (level, name) in levels where level > (best?.longEdge ?? 0) {
                guard !Task.isCancelled else { return nil }
                guard let data = read(shard.appendingPathComponent(name)),
                      let preview = bestPreview(in: data, entry: entry) else { continue }
                if preview.longEdge > (best?.longEdge ?? 0) { best = preview }
                if preview.longEdge >= level { break }
            }
        }
        return best
    }

    private func read(_ url: URL) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let resolved = url.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(directory.path + "/"),
              let values = try? resolved.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let length = values.fileSize,
              (4...Self.maxFileBytes).contains(length) else { return nil }
        return try? Data(contentsOf: resolved, options: .mappedIfSafe)
    }

    private func bestPreview(in data: Data, entry: CacheEntry) -> Preview? {
        if data.starts(with: Self.jpegMagic) { return jpeg(data, entry: entry) }
        var offset = 0
        var best: Preview?
        // .lrprev は AgHg チャンクの列。ヘッダはビッグエンディアン。
        while data.count - offset >= 24,
              data[offset ..< offset + 4].elementsEqual(Self.chunkMagic) {
            let header = data[offset + 4 ..< offset + 6].reduce(0) { ($0 << 8) | Int($1) }
            let payload = data[offset + 8 ..< offset + 16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let padding = data[offset + 16 ..< offset + 24].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard header >= 24, header <= data.count - offset,
                  payload <= UInt64(data.count - offset - header),
                  padding <= UInt64(data.count - offset - header) - payload else { break }
            let start = offset + header
            let end = start + Int(payload)
            if payload >= 4, data[start ..< start + 3].elementsEqual(Self.jpegMagic),
               let preview = jpeg(data.subdata(in: start ..< end), entry: entry),
               preview.longEdge > (best?.longEdge ?? 0) {
                best = preview
            }
            offset = end + Int(padding)
        }
        return best
    }

    private func jpeg(_ data: Data, entry: CacheEntry) -> Preview? {
        guard data.starts(with: Self.jpegMagic), data.suffix(2).elementsEqual(Self.jpegEnd),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...65_535).contains(width), (1...65_535).contains(height) else { return nil }
        let exif = (info[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:))
        return Preview(source: source, orientation: entry.orientation ?? exif ?? .up,
                       pixelWidth: width, pixelHeight: height,
                       colorSpace: data.range(of: Self.iccMarker) == nil ? entry.profile : nil)
    }

    private func cacheEntry(for imageID: Int) -> CacheEntry? {
        lock.withLock {
            sqlite3_reset(lookup)
            defer { sqlite3_reset(lookup) }
            sqlite3_bind_int64(lookup, 1, Int64(imageID))
            guard sqlite3_step(lookup) == SQLITE_ROW,
                  let uuid = Self.text(lookup, 0), UUID(uuidString: uuid) != nil,
                  let digest = Self.text(lookup, 1), digest.utf8.count == 32,
                  digest.utf8.allSatisfy({
                      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                  }) else { return nil }
            let orientation = Self.text(lookup, 2).flatMap(Self.orientation)
            let profile = Self.text(lookup, 3).flatMap(Self.colorSpace)
            var levels: [Int] = []
            if let lookupLevels {
                sqlite3_reset(lookupLevels)
                defer { sqlite3_reset(lookupLevels) }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(lookupLevels, 1, uuid, -1, transient)
                sqlite3_bind_text(lookupLevels, 2, digest, -1, transient)
                while sqlite3_step(lookupLevels) == SQLITE_ROW {
                    let dimension = Int(sqlite3_column_int(lookupLevels, 0))
                    if dimension > 0 { levels.append(dimension) }
                }
            }
            return CacheEntry(uuid: uuid, digest: digest, orientation: orientation, profile: profile, levels: levels)
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        let length = Int(sqlite3_column_bytes(statement, column))
        return String(bytes: UnsafeBufferPointer(start: bytes, count: length), encoding: .utf8)
    }

    private static func prepare(_ handle: OpaquePointer, _ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        return sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK ? statement : nil
    }

    private static func orientation(_ value: String) -> CGImagePropertyOrientation? {
        switch value {
        case "AB": return .up
        case "BA": return .upMirrored
        case "CD": return .down
        case "DC": return .downMirrored
        case "AD": return .leftMirrored
        case "BC": return .right
        case "CB": return .rightMirrored
        case "DA": return .left
        default: return nil
        }
    }

    private static func colorSpace(_ value: String) -> CGColorSpace? {
        switch value.lowercased().replacingOccurrences(of: " ", with: "") {
        case "adobergb", "adobergb1998": return adobeRGB
        case "srgb": return sRGB
        case "displayp3", "p3": return CGColorSpace(name: CGColorSpace.displayP3)
        case "prophoto", "prophotorgb", "rommrgb": return CGColorSpace(name: CGColorSpace.rommrgb)
        default:
            // 分からない値を sRGB と決めつけずに記録する（ICC が無い JPEG は sRGB として扱われるため）。
            Logger.shared.log("LightroomPreviewReader: unknown colorProfile '\(value)'; preview keeps no profile")
            return nil
        }
    }
}
