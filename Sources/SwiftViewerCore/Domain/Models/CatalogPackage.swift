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

    static func legacyLocation(for defaultURL: URL) -> URL {
        defaultURL.appendingPathExtension("svdata")
    }

    /// DB、WAL、オフラインプレビューを含むフォルダを一度に移動する。
    @discardableResult
    static func migrateDefaultDirectory(to defaultURL: URL) throws -> Bool {
        let legacyURL = legacyLocation(for: defaultURL)
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: legacyURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue, !manager.fileExists(atPath: defaultURL.path) else { return false }

        try manager.moveItem(at: legacyURL, to: defaultURL)
        return true
    }

    public static var defaultLocation: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
        return pictures.appendingPathComponent("SwiftViewer Catalog", isDirectory: true)
    }
}
