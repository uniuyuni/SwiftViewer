import Foundation
import CoreData
import AppKit
import ImageIO

public protocol MediaRepositoryProtocol {
    func addMediaItem(from url: URL, to catalog: Catalog) async throws -> MediaItem
    func fetchMediaItems(in catalog: Catalog) throws -> [MediaItem]
    func importMediaItems(from urls: [URL], to catalogID: NSManagedObjectID, progress: (@Sendable (Double) -> Void)?) async throws -> [NSManagedObjectID]
}

public class MediaRepository: MediaRepositoryProtocol {
    private let context: NSManagedObjectContext
    private static let importWriter = CatalogImportWriter()

    private actor CatalogImportWriter {
        func write<T>(in context: NSManagedObjectContext, _ changes: () throws -> T) throws -> T {
            try Task.checkCancellation()
            return try context.performAndWait(changes)
        }
    }
    
    public init(context: NSManagedObjectContext = PersistenceController.shared.container.viewContext) {
        self.context = context
    }
    
    public func addMediaItem(from url: URL, to catalog: Catalog) async throws -> MediaItem {
        // Use the injected context
        let context = self.context
        
        // We need to await Exif data, so we can't be inside a synchronous perform block if we were using one.
        // But here we are just using the context directly (assuming main thread or we are careful).
        // Since this is async now, we should ensure we are on the correct actor/queue for the context.
        // If context is viewContext, we should be on MainActor.
        
        let catalogID = catalog.objectID
        let metadata = await ExifReader.shared.readExif(from: url)
        
        return try await context.perform {
            // Fetch catalog inside context
            guard let catalog = try? context.existingObject(with: catalogID) as? Catalog else {
                throw NSError(domain: "MediaRepository", code: 404, userInfo: [NSLocalizedDescriptionKey: "Catalog not found"])
            }
            
            let item = MediaItem(context: context)
            item.id = UUID()
            item.originalPath = url.path
            item.fileName = url.lastPathComponent
            item.importDate = Date()
            item.modifiedDate = Date()
            item.catalog = catalog
            item.fileExists = FileManager.default.fileExists(atPath: url.path)
            
            // Basic attributes
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
                item.fileSize = (attributes[.size] as? Int64) ?? 0
                item.captureDate = attributes[.creationDate] as? Date
            }
            
            // This is synchronous, assuming FileSystemService is actor but we are calling a nonisolated method or we need to await it?
            // FileSystemService.getColorLabel is nonisolated now.
            item.colorLabel = FileSystemService.shared.getColorLabel(from: url)
            
            // Determine type
            let ext = url.pathExtension.lowercased()
            if FileConstants.allowedVideoExtensions.contains(ext) {
                item.mediaType = "video"
            } else {
                item.mediaType = "image"
                
                // Read EXIF
                if let metadata = metadata {
                    let exif = ExifData(context: context)
                    exif.id = UUID()
                    exif.cameraMake = metadata.cameraMake
                    exif.cameraModel = metadata.cameraModel
                    exif.lensMake = metadata.lensMake
                    exif.lensModel = metadata.lensModel
                    exif.focalLength = metadata.focalLength ?? 0
                    exif.aperture = metadata.aperture ?? 0
                    exif.shutterSpeed = metadata.shutterSpeed
                    exif.iso = Int32(metadata.iso ?? 0)
                    exif.dateTimeOriginal = metadata.dateTimeOriginal
                    
                    item.exifData = exif
                    item.width = Int32(metadata.width ?? 0)
                    item.height = Int32(metadata.height ?? 0)
                    item.orientation = Int16(metadata.orientation ?? 1)
                    
                    if let date = metadata.dateTimeOriginal {
                        item.captureDate = date
                    }
                }
            }
            
            try context.save()
            return item
        }
    }
    
    // New method for background import
    public func importMediaItems(from urls: [URL], to catalogID: NSManagedObjectID, progress: (@Sendable (Double) -> Void)? = nil) async throws -> [NSManagedObjectID] {
        try await importMediaItems(from: urls, migration: nil, to: catalogID, progress: progress)
    }

    struct LightroomImportResult {
        let itemIDs: [NSManagedObjectID]
        let previews: LightroomOfflinePreviewImport.Report?
    }

    func importLightroomCatalog(
        at url: URL, to catalogID: NSManagedObjectID, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> LightroomImportResult {
        let export: LightroomCatalogExport
        do {
            export = try JSONDecoder().decode(LightroomCatalogExport.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        } catch {
            throw LightroomCatalogExport.ImportError.invalid("Lightroom Classic プラグインが書き出した JSON を指定してください。")
        }
        try export.validate()
        guard let source = export.catalogPath else {
            let ids = try await importMediaItems(from: [], migration: export, to: catalogID, progress: progress)
            return LightroomImportResult(itemIDs: ids, previews: nil)
        }

        let ids = try await importMediaItems(from: [], migration: export, to: catalogID) { progress?($0 * 0.8) }
        let destination = catalogID.persistentStore?.url?.deletingLastPathComponent()
        let report: LightroomOfflinePreviewImport.Report
        do {
            let items = try await lightroomPreviewItems(export, in: catalogID)
            report = await LightroomOfflinePreviewImport.run(
                items: items, catalogURL: URL(fileURLWithPath: source),
                destination: destination.map { CatalogPackage(url: $0).thumbnailsURL }
            ) { progress?(0.8 + 0.19 * $0) }
        } catch {
            // メタデータは保存済み。同じ移行データを再指定すればプレビュー作成を再開できる。
            // 1 件ではなく、プレビューを作れなかった全件を失敗として数える。
            return LightroomImportResult(
                itemIDs: ids, previews: .init(failed: max(ids.count, 1), firstError: error.localizedDescription))
        }
        if !Task.isCancelled { progress?(1) }
        return LightroomImportResult(itemIDs: ids, previews: report)
    }

    private func lightroomPreviewItems(
        _ export: LightroomCatalogExport, in catalogID: NSManagedObjectID
    ) async throws -> [LightroomOfflinePreviewImport.Item] {
        let lookup = Dictionary(export.photos.filter {
            FileConstants.allowedImageExtensions.contains(($0.path as NSString).pathExtension.lowercased())
        }.map { (URL(fileURLWithPath: $0.path).standardizedFileURL.path, $0) }, uniquingKeysWith: { first, _ in first })
        let background = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        let sourceContext = context
        background.persistentStoreCoordinator = sourceContext.performAndWait { sourceContext.persistentStoreCoordinator }
        return try await background.perform {
            let request = NSFetchRequest<NSDictionary>(entityName: "MediaItem")
            request.predicate = NSPredicate(format: "catalog == %@ AND mediaType == %@", catalogID, "image")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["originalPath", "id", "orientation"]
            return try background.fetch(request).compactMap { row in
                guard let path = row["originalPath"] as? String, let photo = lookup[path],
                      let uuid = row["id"] as? UUID else { return nil }
                return LightroomOfflinePreviewImport.Item(
                    uuid: uuid, url: URL(fileURLWithPath: path),
                    imageID: photo.imageID, orientation: row["orientation"] as? Int)
            }
        }
    }

    private func importMediaItems(
        from urls: [URL], migration: LightroomCatalogExport?, to catalogID: NSManagedObjectID,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> [NSManagedObjectID] {
        let coordinator = context.performAndWait { context.persistentStoreCoordinator }
        guard let coordinator, catalogID.persistentStore?.persistentStoreCoordinator === coordinator else {
            throw NSError(domain: "MediaRepository", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "取り込み先のカタログが見つかりません。"
            ])
        }
        try Task.checkCancellation()
        progress?(0.05)
        let extensions = Set(FileConstants.allAllowedExtensions)
        var migrationPhotos: [URL: LightroomCatalogExport.Photo] = [:]
        let files: [URL]
        if let migration {
            for photo in migration.photos {
                let url = URL(fileURLWithPath: photo.path).standardizedFileURL
                guard extensions.contains(url.pathExtension.lowercased()), migrationPhotos[url] == nil else { continue }
                migrationPhotos[url] = photo
            }
            files = Array(migrationPhotos.keys)
        } else {
            files = scanFiles(from: urls, allowedExtensions: extensions)
        }
        let exportedPhotos = migrationPhotos
        try Task.checkCancellation()

        let bgContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        bgContext.persistentStoreCoordinator = coordinator
        bgContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        let existing = try await bgContext.perform {
            try Self.existingPaths(in: bgContext, catalogID: catalogID, candidates: files)
        }
        let filesToImport = files.filter { !existing.contains($0.path) }
        progress?(0.1)
        guard !filesToImport.isEmpty || !(migration?.collections.isEmpty ?? true) else {
            progress?(1)
            return []
        }

        let imageURLs = filesToImport.filter {
            FileConstants.allowedImageExtensions.contains($0.pathExtension.lowercased())
                && (migration == nil || FileManager.default.fileExists(atPath: $0.path))
        }
        let exifDataMap = try await Self.readImportMetadata(for: imageURLs, progress: progress)
        try Task.checkCancellation()

        let cancellation = ImportCancellation()
        let result = try await withTaskCancellationHandler {
            try await Self.importWriter.write(in: bgContext) {
                try cancellation.check()
                guard let catalog = try bgContext.existingObject(with: catalogID) as? Catalog,
                      !catalog.isDeleted else { throw CocoaError(.managedObjectReferentialIntegrity) }
                // 同じカタログへの並行取り込みが先に保存した写真を再確認する。
                let existingPaths = try Self.existingPaths(in: bgContext, catalogID: catalogID, candidates: filesToImport)

                var savedCount = 0
            
                var importedItems: [MediaItem] = []
                var migratedItems: [String: MediaItem] = [:]
            
                for (index, url) in filesToImport.enumerated() {
                    if index.isMultiple(of: 500) {
                        try cancellation.check()
                        progress?(0.8 + 0.15 * Double(index) / Double(filesToImport.count))
                    }
                    guard !existingPaths.contains(url.path) else { continue }
                
                    let item = MediaItem(context: bgContext)
                    item.id = UUID()
                    item.originalPath = url.path
                    item.fileName = url.lastPathComponent
                    item.catalog = catalog
                    item.importDate = Date()
                    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                    item.fileExists = attributes != nil
                    item.fileSize = (attributes?[.size] as? Int64) ?? 0
                    item.captureDate = attributes?[.creationDate] as? Date
                    item.modifiedDate = (attributes?[.modificationDate] as? Date) ?? Date()
                    item.colorLabel = exifDataMap[url]?.colorLabel ?? FileSystemService.shared.getColorLabel(from: url)
                
                    // Determine type
                    let ext = url.pathExtension.lowercased()
                    if FileConstants.allowedVideoExtensions.contains(ext) {
                        item.mediaType = "video"
                    } else {
                        item.mediaType = "image"
                    
                        // Use pre-loaded EXIF
                        if let metadata = exifDataMap[url] {
                            Self.applyExifMetadata(metadata, to: item, in: bgContext)
                        }
                    
                        if item.fileExists { importedItems.append(item) }
                    }
                    if let photo = exportedPhotos[url] {
                        item.rating = Int16(min(max(photo.rating, 0), 5))
                        item.colorLabel = photo.label
                        item.flagStatus = Int16(min(max(photo.flag, -1), 1))
                        migratedItems[url.path] = item
                    }
                    savedCount += 1
                }

                if let migration {
                    try Self.importCollections(
                        migration.collections, in: bgContext, catalog: catalog, newItems: migratedItems,
                        supportedPaths: Set(files.map(\.path)))
                }

                try cancellation.check()
                progress?(0.95)
                if bgContext.hasChanges {
                    try bgContext.save()
                    print("カタログに \(savedCount) 件を保存しました。")
                }
                return importedItems.map(\.objectID)
            }
        } onCancel: {
            cancellation.cancel()
        }
        progress?(1)
        return result
    }

    static func applyExifMetadata(_ metadata: ExifMetadata, to item: MediaItem, in context: NSManagedObjectContext) {
        // ファイルに値が書かれているものだけを反映する。書かれていない項目（RAW や、Lightroom から
        // 移行した評価・フラグなどカタログにしかない値）は、カタログの値を残す。
        if let rating = metadata.rating { item.rating = Int16(min(max(rating, 0), 5)) }
        item.colorLabel = metadata.colorLabel ?? item.colorLabel
        if let favorite = metadata.isFavorite { item.isFavorite = favorite }
        if let flag = metadata.flagStatus { item.flagStatus = Int16(min(max(flag, -1), 1)) }

        let exif = item.exifData ?? ExifData(context: context)
        if exif.id == nil { exif.id = UUID() }
        exif.cameraMake = metadata.cameraMake
        exif.cameraModel = metadata.cameraModel
        exif.lensMake = metadata.lensMake
        exif.lensModel = metadata.lensModel
        exif.focalLength = metadata.focalLength ?? 0
        exif.aperture = metadata.aperture ?? 0
        exif.shutterSpeed = metadata.shutterSpeed
        exif.iso = Int32(clamping: metadata.iso ?? 0)
        exif.dateTimeOriginal = metadata.dateTimeOriginal

        // Extended Fields
        exif.software = metadata.software
        exif.meteringMode = metadata.meteringMode
        exif.flash = metadata.flash
        exif.whiteBalance = metadata.whiteBalance
        exif.exposureProgram = metadata.exposureProgram
        exif.exposureCompensation = metadata.exposureCompensation ?? 0.0

        // New Fields
        exif.brightnessValue = metadata.brightnessValue ?? 0.0
        exif.exposureBias = metadata.exposureBias ?? 0.0
        exif.serialNumber = metadata.serialNumber
        exif.title = metadata.title
        exif.caption = metadata.caption
        exif.latitude = metadata.latitude ?? 0.0
        exif.longitude = metadata.longitude ?? 0.0
        exif.altitude = metadata.altitude ?? 0.0
        exif.imageDirection = metadata.imageDirection ?? 0.0

        if let raw = metadata.rawProps {
            exif.rawProps = try? JSONSerialization.data(withJSONObject: raw, options: [])
        }

        item.exifData = exif
        item.width = Int32(clamping: metadata.width ?? 0)
        item.height = Int32(clamping: metadata.height ?? 0)
        item.orientation = Int16(clamping: metadata.orientation ?? 1)

        if let date = metadata.dateTimeOriginal {
            item.captureDate = date
        }
    }

    private static func importCollections(
        _ groups: [LightroomCatalogExport.Group], in context: NSManagedObjectContext,
        catalog: Catalog, newItems: [String: MediaItem], supportedPaths: Set<String>
    ) throws {
        guard !groups.isEmpty else { return }
        let request = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "catalog == %@", catalog)
        var items = newItems
        if supportedPaths.count > newItems.count {
            for item in try context.fetch(request) {
                guard let path = item.originalPath, supportedPaths.contains(path), items[path] == nil else { continue }
                items[path] = item
            }
        }
        let collectionRequest = NSFetchRequest<Collection>(entityName: "Collection")
        collectionRequest.predicate = NSPredicate(format: "catalog == %@ AND type == %@", catalog, "regular")
        var collections = Dictionary(
            try context.fetch(collectionRequest).compactMap { item in item.name.map { ($0, item) } },
            uniquingKeysWith: { first, _ in first })
        for group in groups {
            let name = group.name
            let collection: Collection
            if let existing = collections[name] {
                collection = existing
            } else {
                collection = Collection(context: context)
                collection.id = UUID()
                collection.name = name
                collection.type = "regular"
                collection.catalog = catalog
                collections[name] = collection
            }
            let members = group.paths.compactMap { items[URL(fileURLWithPath: $0).standardizedFileURL.path] }
            collection.mutableSetValue(forKey: "mediaItems").addObjects(from: members)
        }
    }

    private static func existingPaths(
        in context: NSManagedObjectContext, catalogID: NSManagedObjectID, candidates: [URL]
    ) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let request = NSFetchRequest<NSDictionary>(entityName: "MediaItem")
        if candidates.count <= 400 {
            request.predicate = NSPredicate(format: "catalog == %@ AND originalPath IN %@", catalogID, candidates.map(\.path))
        } else {
            request.predicate = NSPredicate(format: "catalog == %@", catalogID)
        }
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["originalPath"]
        return Set(try context.fetch(request).compactMap { $0["originalPath"] as? String })
    }

    private static func readImportMetadata(
        for urls: [URL], progress: (@Sendable (Double) -> Void)?
    ) async throws -> [URL: ExifMetadata] {
        let chunks = urls.chunked(into: 200)
        let workerCount = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        return try await withThrowingTaskGroup(of: (Int, [URL: ExifMetadata]).self) { group in
            var remaining = chunks.makeIterator()
            for _ in 0..<workerCount {
                guard let chunk = remaining.next() else { break }
                group.addTask { (chunk.count, await ExifReader.shared.readExifBatch(from: chunk)) }
            }
            var metadata: [URL: ExifMetadata] = [:]
            var completed = 0
            while let (count, result) = try await group.next() {
                try Task.checkCancellation()
                completed += count
                metadata.merge(result) { _, new in new }
                progress?(0.1 + 0.7 * Double(completed) / Double(urls.count))
                if let chunk = remaining.next() {
                    group.addTask { (chunk.count, await ExifReader.shared.readExifBatch(from: chunk)) }
                }
            }
            return metadata
        }
    }

    private final class ImportCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.withLock { cancelled = true }
        }

        func check() throws {
            if lock.withLock({ cancelled }) { throw CancellationError() }
        }
    }

    public func fetchMediaItems(in catalog: Catalog) throws -> [MediaItem] {
        let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "catalog == %@", catalog)
        request.relationshipKeyPathsForPrefetching = ["exifData"] // Prefetch ExifData to avoid N+1 faults
        request.sortDescriptors = [NSSortDescriptor(keyPath: \MediaItem.importDate, ascending: false)]
        return try context.fetch(request)
    }
    
    private func generateThumbnail(for url: URL) -> NSImage? {
        let ext = url.pathExtension.lowercased()
        let isRaw = FileConstants.allowedImageExtensions.contains(ext) && !["jpg", "jpeg", "png", "heic", "tiff", "gif", "webp"].contains(ext)
        
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: !isRaw,
            kCGImageSourceThumbnailMaxPixelSize: 300
        ]
        
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
    }
    
    private func scanFiles(from urls: [URL], allowedExtensions: Set<String>) -> [URL] {
        var filesToImport: [URL] = []
        var seenPaths = Set<String>()

        func appendIfSupported(_ url: URL) {
            guard allowedExtensions.contains(url.pathExtension.lowercased()),
                  seenPaths.insert(url.path).inserted else { return }
            filesToImport.append(url)
        }

        for url in urls {
            guard !Task.isCancelled else { break }
            let url = url.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                guard let enumerator = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let fileURL as URL in enumerator {
                    guard !Task.isCancelled else { break }
                    if allowedExtensions.contains(fileURL.pathExtension.lowercased()),
                        (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false {
                        appendIfSupported(fileURL.standardizedFileURL)
                    }
                }
            } else {
                appendIfSupported(url)
            }
        }
        return filesToImport
    }
    
    // MARK: - Favorite and Flag Status
    
    public func updateFavorite(for items: [MediaItem], isFavorite: Bool) {
        context.performAndWait {
            for item in items {
                item.isFavorite = isFavorite
            }
            try? self.context.save()
        }
    }
    
    public func updateFlagStatus(for items: [MediaItem], status: Int16) {
        context.performAndWait {
            for item in items {
                item.flagStatus = status
                // Also update legacy isFlagged for compatibility
                item.isFlagged = (status != 0)
            }
            try? self.context.save()
        }
    }
}
