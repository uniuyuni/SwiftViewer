import SwiftUI
import CoreData

@MainActor
class CatalogViewModel: ObservableObject {
    @Published var catalogs: [Catalog] = []
    @Published var currentCatalog: Catalog?
    /// カタログごとの写真の数（一覧の Photos 列。中身を読まずに数だけ数える）。
    @Published private(set) var photoCounts: [NSManagedObjectID: Int] = [:]
    
    private var repository: CatalogRepositoryProtocol

    init(repository: CatalogRepositoryProtocol? = nil) {
        self.repository = repository ?? CatalogRepository()
        loadCatalogs()
    }

    /// Rebind to the current Core Data stack (e.g. after opening another catalog package).
    func reloadFromCurrentStore() {
        repository = CatalogRepository(context: PersistenceController.shared.container.viewContext)
        loadCatalogs()
    }
    
    func loadCatalogs() {
        do {
            catalogs = try repository.fetchCatalogs()
        } catch {
            print("Failed to fetch catalogs: \(error)")
        }
        photoCounts = Dictionary(uniqueKeysWithValues: catalogs.map { catalog in
            let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
            request.predicate = NSPredicate(format: "catalog == %@", catalog)
            return (catalog.objectID, (try? catalog.managedObjectContext?.count(for: request)) ?? 0)
        })
    }

    /// 「New Catalog」「New Catalog 2」… のうち、まだ使われていない名前。
    static func newCatalogName(existing: [String]) -> String {
        let names = Set(existing)
        var name = "New Catalog"
        var number = 2
        while names.contains(name) {
            name = "New Catalog \(number)"
            number += 1
        }
        return name
    }
    
    @discardableResult
    func createCatalog(name: String) -> Catalog? {
        do {
            let newCatalog = try repository.createCatalog(name: name)
            loadCatalogs()
            currentCatalog = newCatalog
            return newCatalog
        } catch {
            print("Failed to create catalog: \(error)")
            return nil
        }
    }
    
    func deleteCatalog(_ catalog: Catalog) {
        do {
            try repository.deleteCatalog(catalog)
            loadCatalogs()
            if currentCatalog == catalog {
                currentCatalog = nil
            }
        } catch {
            print("Failed to delete catalog: \(error)")
        }
    }
    
    func renameCatalog(_ catalog: Catalog, newName: String) {
        do {
            try repository.renameCatalog(catalog, newName: newName)
            loadCatalogs()
        } catch {
            print("Failed to rename catalog: \(error)")
        }
    }
}
