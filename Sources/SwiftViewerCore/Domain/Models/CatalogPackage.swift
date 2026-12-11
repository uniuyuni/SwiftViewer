import Foundation

public struct CatalogPackage: Codable, Equatable {
    public let url: URL
    
    public var databaseURL: URL {
        url.appendingPathComponent("Catalog.sqlite")
    }
    
    public var thumbnailsURL: URL {
        url.appendingPathComponent("Thumbnails")
    }
    
    public var name: String {
        url.deletingPathExtension().lastPathComponent
    }
    
    public init(url: URL) {
        self.url = url
    }
    
    public func ensureDirectoryStructure() throws {
        let fileManager = FileManager.default
        
        // Create package directory
        if !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        
        // Create thumbnails directory
        if !fileManager.fileExists(atPath: thumbnailsURL.path) {
            try fileManager.createDirectory(at: thumbnailsURL, withIntermediateDirectories: true)
        }
    }
    
    /// 新しく作るカタログの場所。旧形式の拡張子 .svdata が付いていれば外す。
    static func newCatalogLocation(for url: URL) -> URL {
        url.pathExtension.lowercased() == "svdata" ? url.deletingPathExtension() : url
    }

    /// 既定の Library のフォルダ名（2.127 から。画面の呼び名「Library」に合わせた）。
    static let defaultName = "SwiftViewer Library"
    /// 以前の既定のフォルダ名。新しい順（2.126 までの「SwiftViewer Catalog」、その前の .svdata 付き）。
    static let legacyNames = ["SwiftViewer Catalog", "SwiftViewer Catalog.svdata"]

    /// 既定の場所と同じフォルダにある、以前の既定の場所。
    static func legacyLocations(for defaultURL: URL) -> [URL] {
        let parent = defaultURL.deletingLastPathComponent()
        return legacyNames.map { parent.appendingPathComponent($0, isDirectory: true) }
    }

    /// 以前の既定のフォルダがあり、新しい場所がまだ無ければ、DB・WAL・オフラインプレビューを含む
    /// フォルダごと一度に改名する。移したら元の場所を返す。新しい場所が既にあれば両方そのまま。
    @discardableResult
    static func migrateDefaultDirectory(to defaultURL: URL) throws -> URL? {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: defaultURL.path) else { return nil }
        for legacyURL in legacyLocations(for: defaultURL) {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: legacyURL.path, isDirectory: &isDirectory), isDirectory.boolValue
            else { continue }
            try manager.moveItem(at: legacyURL, to: defaultURL)
            return legacyURL
        }
        return nil
    }

    public static var defaultLocation: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
        return pictures.appendingPathComponent(defaultName, isDirectory: true)
    }
}
