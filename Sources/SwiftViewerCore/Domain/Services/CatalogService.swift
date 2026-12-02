import Foundation
import CoreData

public class CatalogService {
    public static let shared = CatalogService()
    
    private let lastOpenedCatalogKey = "LastOpenedCatalogPath"
    public private(set) var currentPackage: CatalogPackage?
    
    private init() {}
    
    public func loadDefaultCatalog() {
        let previousURL = UserDefaults.standard.string(forKey: lastOpenedCatalogKey).flatMap(URL.init(string:))
        let url = Self.startupLocation(defaultURL: CatalogPackage.defaultLocation, previousURL: previousURL)
        if FileManager.default.fileExists(atPath: url.path) {
            openCatalog(at: url)
        } else {
            createCatalog(at: url)
        }
    }

    static func startupLocation(defaultURL: URL, previousURL: URL?) -> URL {
        let legacyURL = CatalogPackage.legacyLocation(for: defaultURL)
        let migrated: Bool
        do {
            migrated = try CatalogPackage.migrateDefaultDirectory(to: defaultURL)
        } catch {
            migrated = false
            Logger.shared.log("既定のカタログフォルダの名前を変更できませんでした: \(error)")
        }

        let manager = FileManager.default
        if let previousURL, previousURL.isFileURL {
            let moved = migrated && previousURL.standardizedFileURL.path == legacyURL.standardizedFileURL.path
            let url = moved ? defaultURL : previousURL
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url
            }
        }

        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: defaultURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return defaultURL
        }
        if manager.fileExists(atPath: CatalogPackage(url: legacyURL).databaseURL.path) {
            return legacyURL
        }
        return defaultURL
    }

    public func createCatalog(at url: URL) {
        let package = CatalogPackage(url: url)
        do {
            try package.ensureDirectoryStructure()
            openCatalog(at: url)
        } catch {
            print("Failed to create catalog at \(url): \(error)")
        }
    }
    
    public func openCatalog(at url: URL) {
        let package = CatalogPackage(url: url)
        currentPackage = package
        
        // Update Persistence
        PersistenceController.shared.switchToCatalog(at: package.databaseURL)
        
        // Update Cache
        ThumbnailCacheService.shared.updateCacheDirectory(to: package.thumbnailsURL)
        
        // Save preference
        UserDefaults.standard.set(url.absoluteString, forKey: lastOpenedCatalogKey)
        
        print("Opened catalog at: \(url.path)")
    }
    
    /// カタログを安全に開く。DBが壊れている/互換性が無い等でCoreDataストアが読み込めない場合はthrowし、
    /// currentPackage や lastOpenedCatalogKey などの状態を更新しない。
    @MainActor
    public func openCatalogSafely(at url: URL) async throws {
        let package = CatalogPackage(url: url)
        
        guard FileManager.default.fileExists(atPath: package.databaseURL.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: package.databaseURL.path])
        }

        // 先にストアが読めるかを確認（成功した場合のみ状態を更新）
        try await PersistenceController.shared.switchToCatalogAsync(at: package.databaseURL)
        
        currentPackage = package
        ThumbnailCacheService.shared.updateCacheDirectory(to: package.thumbnailsURL)
        UserDefaults.standard.set(url.absoluteString, forKey: lastOpenedCatalogKey)
        
        print("Opened catalog at: \(url.path)")
    }
}
