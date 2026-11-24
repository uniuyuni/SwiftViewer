import Foundation

struct FileSortService {
    static func sortFiles(
        _ files: [FileItem], by option: MainViewModel.SortOption, ascending: Bool,
        metadataCache: [URL: ExifMetadata] = [:]
    ) -> [FileItem] {
        let keys = files.map { file -> SortKey in
            let filename = file.url.lastPathComponent as NSString
            let ext = filename.pathExtension.lowercased()
            return SortKey(
                file: file, name: file.displayName ?? (filename as String),
                stem: option == .name ? filename.deletingPathExtension : "",
                fileExtension: ext, isRaw: rgbExtensions.contains(ext) == false && imageExtensions.contains(ext),
                date: option == .date
                    ? metadataCache[file.url]?.dateTimeOriginal ?? file.creationDate ?? file.modificationDate ?? .distantPast
                    : .distantPast
            )
        }

        return keys.sorted { left, right in
            switch option {
            case .name where left.stem == right.stem:
                if left.isRaw != right.isRaw { return !left.isRaw }
                return left.fileExtension < right.fileExtension
            case .date where left.date != right.date:
                return ascending ? left.date < right.date : left.date > right.date
            case .size where left.file.fileSize != right.file.fileSize:
                let leftSize = left.file.fileSize ?? 0
                let rightSize = right.file.fileSize ?? 0
                if leftSize != rightSize { return ascending ? leftSize < rightSize : leftSize > rightSize }
            default:
                break
            }

            let comparison = left.name.localizedStandardCompare(right.name)
            return comparison == (ascending ? .orderedAscending : .orderedDescending)
        }.map(\.file)
    }

    private static let rgbExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "tiff", "gif", "webp"]
    private static let imageExtensions = Set(FileConstants.allowedImageExtensions)

    private struct SortKey {
        let file: FileItem
        let name: String
        let stem: String
        let fileExtension: String
        let isRaw: Bool
        let date: Date
    }
}
