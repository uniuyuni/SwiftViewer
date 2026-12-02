import Foundation
import SQLite3

public class PhotosLibraryService {
    public static let shared = PhotosLibraryService()
    
    private init() {}
    
    public func fetchAssets(from libraryURL: URL) async throws -> [PhotosDateGroup] {
        let databaseURL = libraryURL.appendingPathComponent("database/Photos.sqlite")
        
        // Check if database exists
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            throw PhotosLibraryError.databaseNotFound
        }
        
        // 写真ライブラリは Photos.app のもの。読むだけなので読み取り専用で開き、ファイルを書き換えない。
        var db: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK
        else {
            sqlite3_close(db)
            throw PhotosLibraryError.connectionFailed
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        // ZDIRECTORY / ZFILENAME は新しい macOS では NULL のことが多い。その場合は
        // originals/<UUID の先頭 1 文字>/<UUID>.<拡張子> を探す。
        let sql = """
            SELECT
                ZASSET.ZUUID,
                ZASSET.ZDATECREATED + 978307200,
                ZADDITIONALASSETATTRIBUTES.ZORIGINALFILENAME,
                ZASSET.ZDIRECTORY,
                ZASSET.ZFILENAME
            FROM ZASSET
            JOIN ZADDITIONALASSETATTRIBUTES ON ZADDITIONALASSETATTRIBUTES.ZASSET = ZASSET.Z_PK
            WHERE ZASSET.ZTRASHEDSTATE = 0
            ORDER BY ZASSET.ZDATECREATED DESC
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            let errorMsg = String(cString: sqlite3_errmsg(db))
            Logger.shared.log("Photos library query failed: \(errorMsg)")
            throw PhotosLibraryError.queryFailed(errorMsg)
        }
        defer { sqlite3_finalize(statement) }

        let originalsURL = libraryURL.appendingPathComponent("originals")
        // フォルダの一覧は 1 フォルダにつき 1 回だけ読む（以前は 1 件ごとに読み直して O(n²) だった）。
        var listings: [String: [String]] = [:]
        func files(in directory: String) -> [String] {
            if let cached = listings[directory] { return cached }
            let names = (try? FileManager.default.contentsOfDirectory(
                atPath: originalsURL.appendingPathComponent(directory).path)) ?? []
            listings[directory] = names
            return names
        }
        func exists(_ directory: String, _ name: String) -> Bool {
            files(in: directory).contains(name)
        }
        func size(_ directory: String, _ name: String) -> Int64 {
            let url = originalsURL.appendingPathComponent(directory).appendingPathComponent(name)
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }

        var assets: [PhotosAsset] = []
        var missing = 0
        while sqlite3_step(statement) == SQLITE_ROW {
            try Task.checkCancellation()
            guard let uuidPtr = sqlite3_column_text(statement, 0),
                  let filenamePtr = sqlite3_column_text(statement, 2) else { continue }

            let uuid = String(cString: uuidPtr)
            let filename = String(cString: filenamePtr)
            let date = Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))

            var directory = ""
            var path = ""
            if let dirPtr = sqlite3_column_text(statement, 3), let filePtr = sqlite3_column_text(statement, 4) {
                directory = String(cString: dirPtr)
                path = String(cString: filePtr)
            }

            if directory.isEmpty || path.isEmpty || !exists(directory, path) {
                directory = String(uuid.prefix(1))
                path = "\(uuid).\((filename as NSString).pathExtension)"
                if !exists(directory, path) {
                    // UUID_4.ext や拡張子違いにも対応する。
                    let lower = uuid.lowercased()
                    if let found = files(in: directory).first(where: { $0.lowercased().hasPrefix(lower) }) {
                        path = found
                    } else {
                        missing += 1
                    }
                }
            }

            assets.append(PhotosAsset(
                id: uuid, filename: filename, date: date, directory: directory, path: path,
                libraryURL: libraryURL, fileSize: size(directory, path)))

            // JPEG/HEIC と同じフォルダにある、同じ UUID で始まる RAW を別の項目として加える。
            let assetExt = (path as NSString).pathExtension.lowercased()
            guard ["jpg", "jpeg", "heic", "png"].contains(assetExt), !directory.isEmpty else { continue }
            let lower = uuid.lowercased()
            for rawFile in files(in: directory) where rawFile.lowercased().hasPrefix(lower)
                && FileConstants.rawExtensions.contains((rawFile as NSString).pathExtension.lowercased())
            {
                let rawExt = (rawFile as NSString).pathExtension
                let rawOriginalFilename = "\((filename as NSString).deletingPathExtension).\(rawExt)"
                assets.append(PhotosAsset(
                    id: uuid + "_RAW_" + rawFile, filename: rawOriginalFilename, date: date,
                    directory: directory, path: rawFile, libraryURL: libraryURL,
                    fileSize: size(directory, rawFile)))
            }
        }
        if missing > 0 { Logger.shared.log("Photos library: \(missing) assets not found in originals") }

        // 日付（ローカルの暦日）ごとにまとめる。
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let grouped = Dictionary(grouping: assets) { formatter.string(from: $0.date) }

        return grouped.map { _, value in
            PhotosDateGroup(date: value.first?.date ?? Date(), assets: value)
        }.sorted { $0.id > $1.id }
    }
}

public enum PhotosLibraryError: Error {
    case databaseNotFound
    case connectionFailed
    case queryFailed(String)
}
