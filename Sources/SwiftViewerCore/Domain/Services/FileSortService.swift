import Foundation

struct FileSortService {
    static func sortFiles(
        _ files: [FileItem], by option: MainViewModel.SortOption, ascending: Bool,
        metadataCache: [URL: ExifMetadata] = [:], quickKeys: [URL: ExifMetadata] = [:]
    ) -> [FileItem] {
        let keys = files.map { file -> SortKey in
            let filename = file.url.lastPathComponent as NSString
            let ext = filename.pathExtension.lowercased()
            let metadata = metadataCache[file.url] ?? metadataCache[file.url.standardizedFileURL]
            // 全項目のメタデータがまだ無い間は、素早く読んだ撮影日時・評価（`ExifReader.readSortKeys`）で並べる。
            let quick = quickKeys[file.url]
            let capturedAt = metadata?.dateTimeOriginal ?? quick?.dateTimeOriginal
            let name = file.displayName ?? (filename as String)
            return SortKey(
                file: file, name: name,
                stem: option == .name ? (name as NSString).deletingPathExtension : "",
                fileExtension: ext, isRaw: rgbExtensions.contains(ext) == false && imageExtensions.contains(ext),
                date: option == .date
                    ? capturedAt ?? file.creationDate ?? file.modificationDate ?? .distantPast
                    : capturedAt,
                attributeValue: attributeValue(for: file, metadata: metadata, quick: quick, option: option),
                colorLabel: option == .colorLabel ? metadata?.colorLabel ?? file.colorLabel ?? "" : ""
            )
        }

        return keys.sorted { left, right in
            switch option {
            case .name:
                // 拡張子を除いた名前 → 同じなら RGB を先 → 拡張子、の順に比べる（どの組でも同じ規則なので
                // 並びが一意に決まる。以前は名前全体の比較と混ざり、順序が定まらない組があった）。
                let comparison = left.stem.localizedStandardCompare(right.stem)
                if comparison != .orderedSame {
                    return comparison == (ascending ? .orderedAscending : .orderedDescending)
                }
                if left.isRaw != right.isRaw { return !left.isRaw }
                if left.fileExtension != right.fileExtension { return left.fileExtension < right.fileExtension }
            case .date, .exifDate:
                if left.date != right.date {
                    guard let leftDate = left.date else { return false }
                    guard let rightDate = right.date else { return true }
                    return ascending ? leftDate < rightDate : leftDate > rightDate
                }
            case .colorLabel:
                let comparison = left.colorLabel.localizedStandardCompare(right.colorLabel)
                if comparison != .orderedSame {
                    return comparison == (ascending ? .orderedAscending : .orderedDescending)
                }
            case .size, .rating, .favorite, .flag:
                if left.attributeValue != right.attributeValue {
                    return ascending ? left.attributeValue < right.attributeValue : left.attributeValue > right.attributeValue
                }
            default:
                break
            }

            let comparison = left.name.localizedStandardCompare(right.name)
            return comparison == (ascending ? .orderedAscending : .orderedDescending)
        }.map(\.file)
    }

    private static func attributeValue(
        for file: FileItem, metadata: ExifMetadata?, quick: ExifMetadata?, option: MainViewModel.SortOption
    ) -> Int64 {
        switch option {
        case .size: return file.fileSize ?? 0
        case .rating: return Int64(metadata?.rating ?? file.rating ?? quick?.rating ?? 0)
        case .favorite: return metadata?.isFavorite ?? file.isFavorite ?? false ? 1 : 0
        case .flag: return Int64(metadata?.flagStatus ?? Int(file.flagStatus ?? 0))
        default: return 0
        }
    }

    private static let rgbExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "tiff", "gif", "webp"]
    private static let imageExtensions = Set(FileConstants.allowedImageExtensions)

    private struct SortKey {
        let file: FileItem
        let name: String
        let stem: String
        let fileExtension: String
        let isRaw: Bool
        let date: Date?
        let attributeValue: Int64
        let colorLabel: String
    }
}
