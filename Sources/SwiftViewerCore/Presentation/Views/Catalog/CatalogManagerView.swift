import AppKit
import CoreData
import SwiftUI

/// カタログ管理（docs/catalog-manager-redesign.md）。ディスク上のフォルダを「Library」、その中の
/// 写真をまとめる単位を「Catalog」と呼び分ける。上の帯が Library、下の表がその中の Catalog。
/// 行を選んだだけでは切り替えず、Open（またはダブルクリック）で切り替えて閉じる。
struct CatalogManagerView: View {
    @StateObject private var viewModel = CatalogViewModel()
    @Binding var selectedCatalog: Catalog?
    var isImporting: Bool = false

    @State private var selection: NSManagedObjectID?
    @State private var sortOrder = [KeyPathComparator(\Row.name, comparator: .localizedStandard)]
    @State private var catalogToDelete: Row?

    @Environment(\.dismiss) private var dismiss

    struct Row: Identifiable {
        let id: NSManagedObjectID
        let catalog: Catalog
        let name: String
        let photos: Int
        let modified: Date
    }

    private var rows: [Row] {
        viewModel.catalogs.map { catalog in
            Row(id: catalog.objectID, catalog: catalog, name: catalog.name ?? "Untitled",
                photos: viewModel.photoCounts[catalog.objectID] ?? 0, modified: catalog.modifiedDate ?? .distantPast)
        }
        .sorted(using: sortOrder)
    }

    private func row(_ id: NSManagedObjectID?) -> Row? {
        guard let id else { return nil }
        return rows.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            libraryHeader
            Divider()
            catalogTable
            Divider()
            footer
        }
        .frame(minWidth: 520, idealWidth: 580, minHeight: 380, idealHeight: 460)
        .onAppear { selection = selectedCatalog?.objectID }
        .onReceive(NotificationCenter.default.publisher(for: .coreDataStackChanged)) { _ in
            viewModel.reloadFromCurrentStore()
            selection = nil
        }
        .alert("エラー", isPresented: Binding(
            get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("Delete Catalog?", isPresented: Binding(
            get: { catalogToDelete != nil }, set: { if !$0 { catalogToDelete = nil } }),
            presenting: catalogToDelete
        ) { row in
            Button("Delete", role: .destructive) { delete(row) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("""
                The \(row.photos.formatted()) photos registered in '\(row.name)' will be removed from this catalog, \
                along with its collections. The original files are not deleted. This cannot be undone.
                """)
        }
    }

    // MARK: - Library

    private var libraryHeader: some View {
        let library = CatalogService.shared.currentPackage?.url
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "books.vertical")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library").font(.caption).foregroundStyle(.secondary)
                    Text(library?.deletingPathExtension().lastPathComponent ?? "No Library").font(.headline)
                    if let library {
                        Text((library.path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                if let library {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library]) }
                }
            }
            HStack {
                Button("New Library…") { NotificationCenter.default.post(name: .requestNewCatalog, object: nil) }
                Button("Open Library…") { NotificationCenter.default.post(name: .requestOpenCatalog, object: nil) }
                let recents = CatalogService.shared.recentLibraryURLs
                if !recents.isEmpty {
                    Menu("Open Recent") {
                        ForEach(recents, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                NotificationCenter.default.post(name: .requestOpenCatalog, object: url)
                            }
                            .help((url.path as NSString).abbreviatingWithTildeInPath)
                        }
                    }
                    .fixedSize()
                }
            }
            .disabled(isImporting)
        }
        .padding()
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Catalogs

    private var catalogTable: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                HStack(spacing: 6) {
                    Image(systemName: row.id == selectedCatalog?.objectID ? "checkmark" : "book.closed")
                        .foregroundStyle(row.id == selectedCatalog?.objectID ? Color.accentColor : .secondary)
                        .frame(width: 16)
                    Text(row.name)
                }
            }
            TableColumn("Photos", value: \.photos) { row in
                Text(row.photos.formatted()).monospacedDigit()
            }
            .width(min: 60, ideal: 80, max: 120)
            TableColumn("Modified", value: \.modified) { row in
                Text(row.modified, format: .dateTime.year().month().day())
            }
            .width(min: 80, ideal: 110, max: 160)
        }
        .contextMenu(forSelectionType: NSManagedObjectID.self) { ids in
            if let row = row(ids.first) {
                Button("Open") { open(row) }
                Button("Rename…") { rename(row) }
                Divider()
                Button("Delete…", role: .destructive) { catalogToDelete = row }
                    .disabled(isImporting)
            }
        } primaryAction: { ids in
            if let row = row(ids.first) { open(row) }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { addCatalog() } label: { Image(systemName: "plus") }
                .help("New Catalog")
                .disabled(isImporting)
            Button { catalogToDelete = row(selection) } label: { Image(systemName: "minus") }
                .help("Delete Catalog")
                .disabled(row(selection) == nil || isImporting)
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Open") { if let row = row(selection) { open(row) } }
                .keyboardShortcut(.defaultAction)
                .disabled(row(selection) == nil)
        }
        .padding()
    }

    // MARK: - Actions

    private func open(_ row: Row) {
        selectedCatalog = row.catalog
        dismiss()
    }

    private func addCatalog() {
        let suggested = CatalogViewModel.newCatalogName(existing: viewModel.catalogs.compactMap(\.name))
        TextInputAlert.presentLater {
            guard let name = TextInputAlert.run(
                title: "New Catalog", text: suggested, placeholder: "Catalog Name", confirmTitle: "Create")
            else { return }
            if let created = viewModel.createCatalog(name: name) { selection = created.objectID }
        }
    }

    private func rename(_ row: Row) {
        TextInputAlert.presentLater {
            guard let name = TextInputAlert.run(
                title: "Rename Catalog", text: row.name, placeholder: "Catalog Name", confirmTitle: "Rename"),
                name != row.name
            else { return }
            viewModel.renameCatalog(row.catalog, newName: name)
        }
    }

    private func delete(_ row: Row) {
        let wasCurrent = selectedCatalog?.objectID == row.id
        viewModel.deleteCatalog(row.catalog)
        if selection == row.id { selection = nil }
        if wasCurrent { selectedCatalog = nil }
    }
}
