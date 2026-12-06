import Foundation

/// SwiftViewerCore のリソースバンドル（SwiftViewer_SwiftViewerCore.bundle）を探す。
///
/// SwiftPM が生成する `Bundle.module` は「.app の直下」と「ビルド時の絶対パス」しか見ず、
/// 見つからないと assertionFailure / fatalError で落ちる。配布用の .app では
/// バンドルを署名に通る場所である Contents/Resources に置くため、
/// `Bundle.module` は使わず、ここで自前に探す。
enum CoreResourceBundle {
    static let bundleName = "SwiftViewer_SwiftViewerCore.bundle"

    /// 見つからなければ nil を返す（クラッシュはさせない）。
    static let bundle: Bundle? = {
        for directory in candidateDirectories() {
            let url = directory.appendingPathComponent(bundleName, isDirectory: true)
            if let bundle = Bundle(url: url) {
                return bundle
            }
        }
        return nil
    }()

    private static func candidateDirectories() -> [URL] {
        var directories: [URL] = []
        // .app の Contents/Resources（配布用の正しい置き場所）
        if let resourceURL = Bundle.main.resourceURL {
            directories.append(resourceURL)
        }
        // .app の直下、または `swift run` で実行ファイルが置かれたビルドディレクトリ
        directories.append(Bundle.main.bundleURL)
        // 実行ファイルと同じディレクトリ（シンボリックリンクを解決した実体の場所も見る）
        if let executableURL = Bundle.main.executableURL {
            directories.append(executableURL.deletingLastPathComponent())
            directories.append(executableURL.resolvingSymlinksInPath().deletingLastPathComponent())
        }
        // テスト時は .xctest の隣にバンドルがある
        let codeBundle = Bundle(for: PersistenceController.self)
        if let resourceURL = codeBundle.resourceURL {
            directories.append(resourceURL)
        }
        directories.append(codeBundle.bundleURL.deletingLastPathComponent())
        return directories
    }
}
