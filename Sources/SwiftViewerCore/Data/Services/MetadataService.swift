import Foundation

/// ファイルのメタデータ書き込みに関する問い合わせ。書き込み自体は ExifToolWriter が行う。
class MetadataService {
    static let shared = MetadataService()

    /// ExifTool が使えるか（読み取り・書き込みと同じ規則で探す）。
    func isExifToolAvailable() -> Bool {
        ExifToolWriter.toolPath() != nil
    }
}
