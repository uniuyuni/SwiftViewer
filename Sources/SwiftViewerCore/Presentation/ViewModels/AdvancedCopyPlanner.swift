import Foundation

/// 詳細コピー（カード取り込み）の振り分けとコピーの規則。画面から切り離してテストできるようにしている。
enum AdvancedCopyPlanner {
    /// 撮影日時がどうしても分からない写真を入れるフォルダ名（`0001-01-01` のような日付に紛れ込ませない）。
    static let unknownDateFolder = "Unknown Date"

    /// フォルダ分けの段。並びがそのまま階層の順（docs/advanced-copy-folder-split.md）。
    enum Level: String, CaseIterable, Codable, Sendable {
        case cameraMake, cameraModel, lensMake, lensModel, year, month, date

        var title: String {
            switch self {
            case .cameraMake: return "Camera Make"
            case .cameraModel: return "Camera Model"
            case .lensMake: return "Lens Make"
            case .lensModel: return "Lens Model"
            case .year: return "Year (yyyy)"
            case .month: return "Month (MM)"
            case .date: return "Date (yyyy-MM-dd)"
            }
        }

        /// 値が無い写真を入れるフォルダ名。
        var unknownFolder: String {
            switch self {
            case .cameraMake: return "Unknown Camera Make"
            case .cameraModel: return "Unknown Camera Model"
            case .lensMake: return "Unknown Lens Make"
            case .lensModel: return "Unknown Lens Model"
            case .year, .month, .date: return AdvancedCopyPlanner.unknownDateFolder
            }
        }

        /// EXIF を読まないと決まらない段（日付だけならファイルの日付で足りる）。
        var needsMetadata: Bool { self != .year && self != .month && self != .date }

        func value(_ exif: ExifMetadata?) -> String? {
            let raw: String?
            switch self {
            case .cameraMake: raw = exif?.cameraMake
            case .cameraModel: raw = exif?.cameraModel
            case .lensMake: raw = exif?.lensMake
            case .lensModel: raw = exif?.lensModel
            case .year, .month, .date: raw = nil
            }
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// 1 枚の写真の振り分けに使う情報。
    struct Source: Sendable {
        let file: FileItem
        let date: Date?
        let metadata: ExifMetadata?
    }

    /// 選んだ段（`levels`）で写真を振り分け、コピー先からの相対パスごとにまとめる。段が無ければ
    /// 相対パス "" に全部。並びは段の固定の順。`splitEvents` は Date の段を撮影間隔で区切ったイベント
    /// （`yyyy-MM-dd_HHmm`）にする。イベントは上の段（カメラ・レンズ）のグループの中で区切り、年・月は
    /// イベントの最初の 1 枚で決める。前の段と同じ値（大文字小文字・前後の空白は無視）の段は作らない。
    static func plan(
        _ sources: [Source], levels: Set<Level>, splitEvents: Bool, gapMinutes: Int, dayFormat: String = "yyyy-MM-dd"
    ) -> [(path: String, files: [FileItem])] {
        let ordered = Level.allCases.filter(levels.contains)
        guard !ordered.isEmpty else { return sources.isEmpty ? [] : [("", sources.map(\.file))] }
        let metadataLevels = ordered.filter(\.needsMetadata)
        let dateLevels = ordered.filter { !$0.needsMetadata }
        let useEvents = splitEvents && levels.contains(.date)

        let year = formatter("yyyy"), month = formatter("MM"), day = formatter(dayFormat)
        let event = formatter("yyyy-MM-dd_HHmm")
        func dateComponents(_ date: Date?, eventStart: Date?) -> [String] {
            dateLevels.map { level in
                guard let date = eventStart ?? date else { return level.unknownFolder }
                switch level {
                case .year: return year.string(from: date)
                case .month: return month.string(from: date)
                default: return eventStart != nil ? event.string(from: date) : day.string(from: date)
                }
            }
        }

        // 上の段（カメラ・レンズ）でまとめる。
        var groups: [[String]: [Source]] = [:]
        for source in sources {
            let key = metadataLevels.map { $0.value(source.metadata) ?? $0.unknownFolder }
            groups[key, default: []].append(source)
        }

        var byPath: [String: [FileItem]] = [:]
        func add(_ components: [String], _ file: FileItem) {
            byPath[folderPath(components), default: []].append(file)
        }
        for (key, members) in groups {
            guard useEvents else {
                for source in members { add(key + dateComponents(source.date, eventStart: nil), source.file) }
                continue
            }
            for source in members where source.date == nil {
                add(key + dateComponents(nil, eventStart: nil), source.file)
            }
            var start: Date?
            var last: Date?
            for source in members.filter({ $0.date != nil }).sorted(by: { $0.date! < $1.date! }) {
                let date = source.date!
                if let previous = last, date.timeIntervalSince(previous) > Double(gapMinutes * 60) { start = date }
                if start == nil { start = date }
                add(key + dateComponents(date, eventStart: start), source.file)
                last = date
            }
        }
        return byPath.keys.sorted().map { ($0, byPath[$0]!) }
    }

    /// 段の値から相対パスを作る。フォルダ名に使えない `/`・`:` は `-` に、前の段と同じ値の段は省く。
    static func folderPath(_ components: [String]) -> String {
        var seen: Set<String> = []
        var names: [String] = []
        for component in components {
            let name = component.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
            names.append(name)
        }
        return names.joined(separator: "/")
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter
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
