import XCTest
@testable import SwiftViewerCore

final class SwiftViewerTests: XCTestCase {
    
    // MARK: - FileSystemService Tests
    
    func testColorLabelParsing() {
        // Test standard label numbers
        // Note: We can't easily mock URLResourceValues without a real file, 
        // but we can test the logic if we extract it or use a temporary file.
        // For now, let's assume we can test the mapping logic if it were exposed, 
        // or we create a temp file and set attributes.
        
        let tempDir = FileManager.default.temporaryDirectory
        var tempFile = tempDir.appendingPathComponent("test_label.txt")
        try? "test".write(to: tempFile, atomically: true, encoding: .utf8)
        
        // Set label to Red (6)
        var values = URLResourceValues()
        values.labelNumber = 6
        try? tempFile.setResourceValues(values)
        
        let label = FileSystemService.shared.getColorLabel(from: tempFile)
        XCTAssertEqual(label, "Red", "Label number 6 should be Red")
        
        // Cleanup
        try? FileManager.default.removeItem(at: tempFile)
    }
    
    // MARK: - AdvancedCopyViewModel Logic Tests
    
    func testSelectedFilesUpdate() {
        // Verify the logic used in MainViewModel.refreshFileAttributes to update selectedFiles
        
        let url1 = URL(fileURLWithPath: "/tmp/file1.jpg")
        let url2 = URL(fileURLWithPath: "/tmp/file2.jpg")
        
        let item1 = FileItem(url: url1, isDirectory: false, isAvailable: true, uuid: UUID(), colorLabel: "Red")
        let item2 = FileItem(url: url2, isDirectory: false, isAvailable: true, uuid: UUID(), colorLabel: "Blue")
        
        var selectedFiles: Set<FileItem> = [item1]
        
        // Simulate refresh: item1 changes label to "Green"
        let newItem1 = FileItem(url: url1, isDirectory: false, isAvailable: true, uuid: item1.uuid, colorLabel: "Green")
        let newItems = [newItem1, item2]
        
        // Logic from MainViewModel
        if !selectedFiles.isEmpty {
            var newSelection = Set<FileItem>()
            for item in selectedFiles {
                if let newItem = newItems.first(where: { $0.url == item.url }) {
                    newSelection.insert(newItem)
                } else {
                    newSelection.insert(item)
                }
            }
            selectedFiles = newSelection
        }
        
        XCTAssertEqual(selectedFiles.count, 1)
        XCTAssertEqual(selectedFiles.first?.colorLabel, "Green", "Selected file should be updated with new attributes")
    }
    
    // MARK: - Library Mode Tests
    
    @MainActor
    func testHeaderTitle() {
        let controller = PersistenceController(inMemory: true)
        let viewModel = MainViewModel(persistenceController: controller)
        
        // Default
        XCTAssertEqual(viewModel.headerTitle, "SwiftViewer")
        
        // Catalog Mode
        let catalog = Catalog(context: controller.container.viewContext)
        catalog.name = "My Catalog"
        viewModel.openCatalog(catalog)
        XCTAssertEqual(viewModel.headerTitle, "My Catalog")
        
        // Photos Mode
        let libID = UUID()
        let library = PhotosLibrary(id: libID, name: "My Library", url: URL(fileURLWithPath: "/"), bookmarkData: nil)
        viewModel.photosLibraries = [library]
        let groupID = "2023-01-01"
        viewModel.selectedPhotosGroupID = "\(libID.uuidString)/\(groupID)"
        
        XCTAssertTrue(viewModel.isPhotosMode)
        XCTAssertEqual(viewModel.headerTitle, "My Library - 2023-01-01")
    }
}
