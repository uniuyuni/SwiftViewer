import Foundation
import CoreData

protocol CatalogRepositoryProtocol {
    func createCatalog(name: String) throws -> Catalog
    func fetchCatalogs() throws -> [Catalog]
    func deleteCatalog(_ catalog: Catalog) throws
    func renameCatalog(_ catalog: Catalog, newName: String) throws
}

class CatalogRepository: CatalogRepositoryProtocol {
    private let context: NSManagedObjectContext
    
    init(context: NSManagedObjectContext = PersistenceController.shared.container.viewContext) {
        self.context = context
    }
    
    func createCatalog(name: String) throws -> Catalog {
        let catalog = Catalog(context: context)
        catalog.id = UUID()
        catalog.name = name
        catalog.createdDate = Date()
        catalog.modifiedDate = Date()
        
        try saveOrRollback()
        return catalog
    }
    
    func fetchCatalogs() throws -> [Catalog] {
        let request: NSFetchRequest<Catalog> = Catalog.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Catalog.name, ascending: true)]
        return try context.fetch(request)
    }
    
    func deleteCatalog(_ catalog: Catalog) throws {
        let request = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "catalog == %@", catalog)
        let thumbnailIDs = try context.fetch(request).compactMap(\.id)
        context.delete(catalog)
        try saveOrRollback()
        // 保存先は今のカタログのものを先に確定し、削除はメインスレッドの外でまとめて行う。
        let previews = ThumbnailCacheService.shared.offlinePreviews()
        Task.detached(priority: .utility) { previews?.delete(ids: thumbnailIDs) }
    }

    func renameCatalog(_ catalog: Catalog, newName: String) throws {
        catalog.name = newName
        catalog.modifiedDate = Date()
        try saveOrRollback()
    }

    /// 保存できなければ変更を取り消す（未保存の変更が残ると、以後の保存や Library の切り替えが止まる）。
    private func saveOrRollback() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
