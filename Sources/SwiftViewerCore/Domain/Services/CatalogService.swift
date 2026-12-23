import Foundation
import CoreData

public class CatalogService {
    public static let shared = CatalogService()
    
    private let lastOpenedCatalogKey = "LastOpenedCatalogPath"
    /// 最近開いた Library（カタログのフォルダ）。新しい順のパス。
    static let recentLibrariesKey = "RecentCatalogLibraries"
    static let recentLibrariesLimit = 10
    public private(set) var currentPackage: CatalogPackage?
    /// 最後にカタログを開けなかったときの説明（画面ができる前の起動時の失敗も後から表示できるように残す）。
    public private(set) var lastOpenFailureMessage: String?
    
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
        let movedFrom: URL?
        do {
            movedFrom = try CatalogPackage.migrateDefaultDirectory(to: defaultURL)
        } catch {
            movedFrom = nil
            Logger.shared.log("既定のカタログフォルダの名前を変更できませんでした: \(error)")
        }

        let manager = FileManager.default
        if let previousURL, previousURL.isFileURL {
            let moved = movedFrom?.standardizedFileURL.path == previousURL.standardizedFileURL.path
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
        // 改名できなかった以前の既定のフォルダが残っていれば、それを開く（新しく空のものを作らない）。
        if let legacyURL = CatalogPackage.legacyLocations(for: defaultURL).first(where: {
            manager.fileExists(atPath: CatalogPackage(url: $0).databaseURL.path)
        }) {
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
            Logger.shared.log("Failed to create catalog at \(url.path): \(error)")
            Self.reportOpenFailure(url: url, error: error)
        }
    }

    /// カタログを開く（新規作成直後を含む）。ストアを読み込めたときだけ、現在のカタログ・
    /// サムネイルの保存先・次回起動時のカタログを切り替える。失敗したら `.catalogOpenFailed` で知らせ、
    /// 前のカタログ（起動時ならメモリ上の仮のストア）のまま変えない。
    public func openCatalog(at url: URL) {
        let package = CatalogPackage(url: url)
        Task { @MainActor in
            do {
                try await PersistenceController.shared.switchToCatalogAsync(at: package.databaseURL) {
                    ThumbnailCacheService.shared.updateCacheDirectory(to: package.thumbnailsURL)
                }
                self.activate(package)
            } catch {
                Logger.shared.log("Failed to open catalog at \(url.path): \(error)")
                Self.reportOpenFailure(url: url, error: error)
            }
        }
    }

    private func activate(_ package: CatalogPackage) {
        lastOpenFailureMessage = nil
        currentPackage = package
        UserDefaults.standard.set(package.url.absoluteString, forKey: lastOpenedCatalogKey)
        let recents = UserDefaults.standard.stringArray(forKey: Self.recentLibrariesKey) ?? []
        UserDefaults.standard.set(Self.recents(recents, adding: package.url), forKey: Self.recentLibrariesKey)
        Logger.shared.log("Opened catalog at: \(package.url.path)")
    }

    /// 最近開いた Library の一覧に `url` を先頭で足す（同じ場所は 1 つ、上限 `recentLibrariesLimit`）。
    static func recents(_ paths: [String], adding url: URL) -> [String] {
        let path = url.standardizedFileURL.path
        return Array(([path] + paths.filter { $0 != path }).prefix(recentLibrariesLimit))
    }

    /// 最近開いた Library のうち、今もあるもの（今開いているものを除く）。
    public var recentLibraryURLs: [URL] {
        let current = currentPackage?.url.standardizedFileURL.path
        return (UserDefaults.standard.stringArray(forKey: Self.recentLibrariesKey) ?? [])
            .filter { $0 != current && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static func reportOpenFailure(url: URL, error: Error) {
        let message = "カタログ「\(url.lastPathComponent)」を開けませんでした。変更は保存されません。\n\(error.localizedDescription)"
        DispatchQueue.main.async {
            CatalogService.shared.lastOpenFailureMessage = message
            NotificationCenter.default.post(name: .catalogOpenFailed, object: nil, userInfo: ["message": message])
        }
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
        try await PersistenceController.shared.switchToCatalogAsync(at: package.databaseURL) {
            ThumbnailCacheService.shared.updateCacheDirectory(to: package.thumbnailsURL)
        }
        
        activate(package)
    }
}

public extension Notification.Name {
    /// カタログを開けなかった（userInfo["message"] に利用者向けの説明）。
    static let catalogOpenFailed = Notification.Name("catalogOpenFailed")
}
