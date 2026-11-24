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
        
        try context.save()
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
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        thumbnailIDs.forEach { ThumbnailCacheService.shared.deleteThumbnail(for: $0) }
    }

    func renameCatalog(_ catalog: Catalog, newName: String) throws {
        catalog.name = newName
        catalog.modifiedDate = Date()
        try context.save()
    }
}
