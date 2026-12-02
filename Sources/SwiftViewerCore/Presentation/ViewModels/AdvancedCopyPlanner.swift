import Foundation

/// 詳細コピー（カード取り込み）の振り分けとコピーの規則。画面から切り離してテストできるようにしている。
enum AdvancedCopyPlanner {
    /// 撮影日時がどうしても分からない写真を入れるフォルダ名（`0001-01-01` のような日付に紛れ込ませない）。
    static let unknownDateFolder = "Unknown Date"

    /// 日付ごと、またはイベント（撮影間隔が `gapMinutes` 分を超えたら区切る）ごとにまとめる。
    static func groups(
        for files: [(FileItem, Date?)], splitEvents: Bool, gapMinutes: Int, dayFormat: String = "yyyy-MM-dd"
    ) -> [(folderName: String, files: [FileItem])] {
        let dated = files.compactMap { file, date in date.map { (file, $0) } }
        let undated = files.filter { $0.1 == nil }.map(\.0)
        var result: [(folderName: String, files: [FileItem])] = []

        if splitEvents {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HHmm"
            var current: [FileItem] = []
            var start: Date?
            var last: Date?
            for (file, date) in dated.sorted(by: { $0.1 < $1.1 }) {
                if let previous = last, date.timeIntervalSince(previous) > Double(gapMinutes * 60), let begin = start {
                    result.append((formatter.string(from: begin), current))
                    current = []
                    start = date
                }
                if start == nil { start = date }
                current.append(file)
                last = date
            }
            if let begin = start, !current.isEmpty { result.append((formatter.string(from: begin), current)) }
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = dayFormat
            let grouped = Dictionary(grouping: dated) { formatter.string(from: $0.1) }
            for key in grouped.keys.sorted() { result.append((key, grouped[key]!.map(\.0))) }
        }
        if !undated.isEmpty { result.append((unknownDateFolder, undated)) }
        return result
    }

    enum Outcome: Equatable {
        case copied(URL)
        /// 行き先に同じファイル（大きさと更新日時が同じ）が既にある。前回コピー済みとみなす。
        case alreadyPresent
        case failed(String)
    }

    /// `source` を `folder` へコピーする。同じ名前で中身の違うファイルがあれば、上書きせず
    /// `名前_2.拡張子` のように別名でコピーする（別のカードやフォルダの IMG_0001 同士など）。
    static func copy(_ source: URL, into folder: URL) -> Outcome {
        let manager = FileManager.default
        let name = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var destination = folder.appendingPathComponent(source.lastPathComponent)
        var suffix = 2
        while manager.fileExists(atPath: destination.path) {
            if isSameFile(source, destination) { return .alreadyPresent }
            let candidate = ext.isEmpty ? "\(name)_\(suffix)" : "\(name)_\(suffix).\(ext)"
            destination = folder.appendingPathComponent(candidate)
            suffix += 1
        }
        do {
            // copyItem は行き先が既にあれば失敗するので、上書きは起きない。拡張属性・日付も保つ。
            try manager.copyItem(at: source, to: destination)
            return .copied(destination)
        } catch {
            return .failed("\(source.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let va = try? a.resourceValues(forKeys: keys), let vb = try? b.resourceValues(forKeys: keys),
            let sa = va.fileSize, sa == vb.fileSize,
            let da = va.contentModificationDate, let db = vb.contentModificationDate
        else { return false }
        return abs(da.timeIntervalSince(db)) < 2
    }
}
