import Foundation

/// Lightroom Classic の書き出しプラグインと共有する移行形式。
struct LightroomCatalogExport: Decodable, Sendable {
    struct Photo: Decodable, Sendable {
        let path: String
        let rating: Int
        let label: String?
        let flag: Int
        let imageID: Int?
    }

    struct Group: Decodable, Sendable {
        let name: String
        let paths: [String]
    }

    let version: Int
    let name: String
    let catalogPath: String?
    let photos: [Photo]
    let collections: [Group]

    func validate() throws {
        guard version == 1 else {
            throw ImportError.invalid("対応していない Lightroom カタログ書き出し形式です。")
        }
        if let catalogPath,
           !catalogPath.hasPrefix("/") || catalogPath.contains("\0")
           || (catalogPath as NSString).pathExtension.lowercased() != "lrcat" {
            throw ImportError.invalid("Lightroom カタログのパスが無効です。")
        }
        guard photos.allSatisfy({ $0.path.hasPrefix("/") && !$0.path.contains("\0") }),
              collections.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ImportError.invalid("写真のパスまたはコレクション名が無効です。macOS で書き出したカタログを指定してください。")
        }
    }

    enum ImportError: LocalizedError {
        case invalid(String)

        var errorDescription: String? {
            switch self {
            case let .invalid(message): message
            }
        }
    }
}
