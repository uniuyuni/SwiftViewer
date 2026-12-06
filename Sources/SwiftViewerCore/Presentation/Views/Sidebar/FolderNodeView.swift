import SwiftUI
import AppKit

struct UIFolderNode: Identifiable {
    let id: String
    let item: FileItem
}

struct FolderNodeView: View {
    let folder: FileItem
    @ObservedObject var viewModel: MainViewModel
    let nodePath: String

    @State private var isExpanded: Bool = false
    @State private var subNodes: [UIFolderNode]? = nil

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if let subNodes = subNodes {
                ForEach(subNodes) { subNode in
                    FolderNodeView(folder: subNode.item, viewModel: viewModel, nodePath: subNode.id)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading)
            }
        } label: {
            HStack {
                Label(folder.name, systemImage: "folder")
                if let count = folder.fileCount {
                    Text("(\(count))")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }
            .contentShape(Rectangle())
            .onDrag {
                DragState.shared.startDrag(url: folder.url)
                return NSItemProvider(object: folder.url as NSURL)
            }
            .onTapGesture {
                viewModel.openFolder(folder)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .background(viewModel.currentFolder?.url == folder.url && viewModel.appMode == .folders ? Color.accentColor : Color.clear)
            .foregroundStyle(viewModel.currentFolder?.url == folder.url ? .white : .primary)
            .cornerRadius(6)
            .onDrop(of: [.fileURL], delegate: FolderDropDelegate(targetFolder: folder, viewModel: viewModel))
            .overlay(
                FolderContextMenu(
                    onRename: {
                        let folderURL = folder.url
                        let currentName = folder.name
                        DispatchQueue.main.async {
                            if let newName = TextInputAlert.run(
                                title: "Rename Folder", text: currentName, confirmTitle: "Rename") {
                                viewModel.renameFolder(url: folderURL, newName: newName)
                            }
                        }
                    },
                    onNewFolder: {
                        let folderURL = folder.url
                        DispatchQueue.main.async {
                            if let name = TextInputAlert.run(
                                title: "New Folder", placeholder: "Folder Name", confirmTitle: "Create") {
                                viewModel.createFolder(at: folderURL, name: name)
                                isExpanded = true
                                loadSubfolders()
                            }
                        }
                    },
                    onMoveToTrash: {
                        let folderURL = folder.url
                        let name = folderURL.lastPathComponent
                        DispatchQueue.main.async {
                            let alert = NSAlert()
                            alert.messageText = "Move to Trash"
                            alert.informativeText = "Move '\(name)' to the Trash?"
                            alert.addButton(withTitle: "Move to Trash")
                            alert.addButton(withTitle: "Cancel")
                            alert.alertStyle = .warning
                            if alert.runModal() == .alertFirstButtonReturn {
                                viewModel.moveFolderToTrash(folderURL)
                            }
                        }
                    }
                )
            )
        }
        .disclosureGroupStyle(CustomSidebarDisclosureStyle())
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                viewModel.expandedFolders.insert(folder.url.path)
                if subNodes == nil {
                    loadSubfolders()
                }
            } else {
                viewModel.expandedFolders.remove(folder.url.path)
            }
        }
        .onChange(of: viewModel.fileSystemRefreshID) { _, _ in
            if isExpanded {
                loadSubfolders()
            }
        }
        .onAppear {
            isExpanded = viewModel.expandedFolders.contains(folder.url.path)
            if isExpanded && subNodes == nil {
                loadSubfolders()
            }
            checkExpansion()
        }
        .onChange(of: viewModel.currentFolder) { _, _ in
            checkExpansion()
        }
    }
    
    private func checkExpansion() {
        guard !isExpanded else { return }
        guard let current = viewModel.currentFolder else { return }
        
        let folderPath = folder.url.standardizedFileURL.path
        let currentPath = current.url.standardizedFileURL.path
        
        if currentPath.hasPrefix(folderPath) && currentPath != folderPath {
            if currentPath.hasPrefix(folderPath + "/") {
                isExpanded = true
            }
        }
    }
    
    private func loadSubfolders() {
        let url = folder.url
        let currentPath = nodePath
        Task.detached(priority: .userInitiated) {
            let folders = FileSystemService.shared.getSubfolders(at: url, calculateCounts: true)
            let nodes = folders.map { UIFolderNode(id: "\(currentPath)/\($0.name)", item: $0) }
            
            await MainActor.run {
                self.subNodes = nodes
            }
        }
    }
}

/// 1 行の文字入力つきダイアログ。空白だけの入力やキャンセルは nil。
enum TextInputAlert {
    @MainActor
    static func run(title: String, text: String = "", placeholder: String = "", confirmTitle: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = text
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        // runModal はボタンへフォーカスを戻すことがあり、そのままでは入力欄にカーソルが出ない。
        // モーダルが始まってから入力欄を選び直す。
        RunLoop.main.perform(inModes: [.modalPanel, .default]) {
            alert.window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}

// MARK: - Folder Context Menu (NSViewRepresentable)
// SwiftUI .contextMenu fires on the outermost List row in nested DisclosureGroups,
// always capturing the root folder. This NSView-based approach ensures right-click
// targets the exact folder that was clicked.

class FolderMenuNSView: NSView {
    var onRename: (() -> Void)?
    var onNewFolder: (() -> Void)?
    var onMoveToTrash: (() -> Void)?

    // Only intercept right-click events; pass through left-click, drag, etc.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        switch event.type {
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
            return super.hitTest(point)
        default:
            return nil
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()

        let rename = NSMenuItem(title: "Rename", action: #selector(doRename), keyEquivalent: "")
        rename.target = self
        menu.addItem(rename)

        let newFolder = NSMenuItem(title: "New Folder...", action: #selector(doNewFolder), keyEquivalent: "")
        newFolder.target = self
        menu.addItem(newFolder)

        menu.addItem(.separator())

        let trash = NSMenuItem(title: "Move to Trash", action: #selector(doMoveToTrash), keyEquivalent: "")
        trash.target = self
        menu.addItem(trash)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func doRename() { onRename?() }
    @objc private func doNewFolder() { onNewFolder?() }
    @objc private func doMoveToTrash() { onMoveToTrash?() }
}

struct FolderContextMenu: NSViewRepresentable {
    var onRename: () -> Void
    var onNewFolder: () -> Void
    var onMoveToTrash: () -> Void

    func makeNSView(context: Context) -> FolderMenuNSView { FolderMenuNSView() }

    func updateNSView(_ nsView: FolderMenuNSView, context: Context) {
        nsView.onRename = onRename
        nsView.onNewFolder = onNewFolder
        nsView.onMoveToTrash = onMoveToTrash
    }
}

struct FolderDropDelegate: DropDelegate {
    let targetFolder: FileItem
    let viewModel: MainViewModel

    func validateDrop(info: DropInfo) -> Bool {
        return info.hasItemsConforming(to: [.fileURL])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // 落とせないフォルダでは .forbidden（performDrop は呼ばれない）。
        // フォルダ行の枠表示はフォルダツリーの作り直し（NSOutlineView 化）で入れる。
        DropProposal(operation: proposedOperation())
    }

    /// 自分自身・自分の下位・今いる親フォルダへのドロップは .forbidden。
    /// 選択中のファイルをドラッグしているときは選択全体で判定する（performDrop と同じ規則）。
    private func proposedOperation() -> DropOperation {
        let modifiers = NSEvent.modifierFlags
        let isOptionPressed = modifiers.contains(.option)
        let isCommandPressed = modifiers.contains(.command)

        guard DragState.shared.isValid, let source = DragState.shared.currentDragSource else {
            // 外部からのドラッグ：元の場所が分からないのでコピーを既定にする。
            if isOptionPressed { return .copy }
            if isCommandPressed { return .move }
            return .copy
        }

        let selected = viewModel.selectedFiles.map(\.url)
        let sources = selected.contains(source) ? selected : [source]
        let targetPath = targetFolder.url.standardizedFileURL.path
        for url in sources {
            let sourcePath = url.standardizedFileURL.path
            if sourcePath == targetPath { return .forbidden }
            let sourcePathWithSlash = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
            if targetPath.hasPrefix(sourcePathWithSlash) { return .forbidden }
            if url.deletingLastPathComponent().standardizedFileURL.path == targetPath { return .forbidden }
        }

        let isDifferentVolume: Bool
        if let sourceVol = try? source.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject,
           let targetVol = try? targetFolder.url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject {
            isDifferentVolume = sourceVol != targetVol
        } else {
            // 取得できないときはパスの先頭で推定する。
            let sourcePath = source.standardizedFileURL.path
            var different = true
            if sourcePath.hasPrefix("/Users") && targetPath.hasPrefix("/Users") {
                different = false
            } else if sourcePath.hasPrefix("/Volumes") && targetPath.hasPrefix("/Volumes") {
                let sourceComponents = source.pathComponents
                let targetComponents = targetFolder.url.pathComponents
                if sourceComponents.count > 2 && targetComponents.count > 2 {
                    different = sourceComponents[2] != targetComponents[2]
                }
            }
            isDifferentVolume = different
        }

        if isDifferentVolume {
            return isCommandPressed ? .move : .copy
        }
        return isOptionPressed ? .copy : .move
    }

    func performDrop(info: DropInfo) -> Bool {
        guard proposedOperation() != .forbidden else {
            DragState.shared.clear()
            return false
        }
        // Clear drag source
        Task { @MainActor in
            DragState.shared.clear()
        }
        
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        
        // Capture modifiers synchronously
        let modifiers = NSEvent.modifierFlags
        let isOptionPressed = modifiers.contains(.option)
        let isCommandPressed = modifiers.contains(.command)
        
        // Process first item to determine action
        _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
            guard let url = url else { return }
            
            // Run in background to avoid freeze
            Task.detached(priority: .userInitiated) {
                // Helper to create FileItem
                func fileItem(for url: URL) -> FileItem {
                    var isDir: ObjCBool = false
                    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    return FileItem(url: url, isDirectory: isDir.boolValue, isAvailable: exists)
                }
                
                // Get selected files from ViewModel (MainActor)
                let selectedFiles = await MainActor.run { viewModel.selectedFiles }
                
                let itemsToProcess: [FileItem]
                if selectedFiles.contains(where: { $0.url == url }) {
                    itemsToProcess = Array(selectedFiles)
                } else {
                    itemsToProcess = [fileItem(for: url)]
                }
                
                // Validate Drops (Recursive/Self)
                let targetPath = targetFolder.url.standardizedFileURL.path
                for item in itemsToProcess {
                    let sourcePath = item.url.standardizedFileURL.path
                    if sourcePath == targetPath { return } // Self
                    
                    let sourcePathWithSlash = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
                    if targetPath.hasPrefix(sourcePathWithSlash) { return } // Recursive
                    
                    if item.url.deletingLastPathComponent().standardizedFileURL.path == targetPath { return } // Parent
                }
                
                // Volume Check
                let sourceValues = try? url.resourceValues(forKeys: [.volumeIdentifierKey])
                let destValues = try? targetFolder.url.resourceValues(forKeys: [.volumeIdentifierKey])
                
                let sourceVol = sourceValues?.volumeIdentifier as? NSObject
                let destVol = destValues?.volumeIdentifier as? NSObject
                let isSameVolume = (sourceVol != nil && destVol != nil && sourceVol == destVol)
                
                // Determine Action
                enum DropAction {
                    case copy, move
                }
                
                let action: DropAction
                if isOptionPressed {
                    action = .copy
                } else if isSameVolume {
                    action = .move
                } else {
                    // Different volume default is Copy
                    if isCommandPressed {
                        action = .move
                    } else {
                        action = .copy
                    }
                }
                
                print("DEBUG: performDrop Action: \(action) for \(itemsToProcess.count) items")
                
                // Perform Action
                await MainActor.run {
                    switch action {
                    case .copy:
                        viewModel.requestCopyFiles(itemsToProcess, to: targetFolder.url)
                    case .move:
                        viewModel.requestMoveFiles(itemsToProcess, to: targetFolder.url)
                    }
                }
            }
        }
        return true
    }
}
