import SwiftUI
import AppKit

/// 1 行の文字入力つきダイアログ。空白だけの入力やキャンセルは nil。
enum TextInputAlert {
    /// メニューが閉じてから（またはクリックの処理が終わってから）ダイアログを出す。`DispatchQueue.main.async` の中で `runModal` すると、
    /// モーダルの間メインキューが止まり、入力欄のカーソルが点滅しない（2.123、単体の AppKit で確認）。
    /// ランループで後回しにすれば、モーダル中もメインキューが動く。
    static func presentLater(_ body: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { body() } }
    }

    @MainActor
    static func run(
        title: String, message: String? = nil, text: String = "", placeholder: String = "", confirmTitle: String
    ) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        if let message { alert.informativeText = message }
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

/// カタログのフォルダ行へのドロップ。コピー／移動の決め方はフォルダツリーと同じ `FolderDropOperation.resolve`。
struct FolderDropDelegate: DropDelegate {
    let targetFolder: FileItem
    let viewModel: MainViewModel

    func validateDrop(info: DropInfo) -> Bool {
        return info.hasItemsConforming(to: [.fileURL])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // 落とせないフォルダでは .forbidden（performDrop は呼ばれない）。
        DropProposal(operation: Self.dropOperation(proposedOperation()))
    }

    private static func dropOperation(_ operation: FolderDropOperation) -> DropOperation {
        switch operation {
        case .copy: return .copy
        case .move: return .move
        case .forbidden: return .forbidden
        }
    }

    /// 内部のドラッグ（選択中のファイルならその全体、そうでなければドラッグした 1 件）の判定。
    /// 外部（Finder など）からのドラッグは、ここでは元の場所が分からないのでボリュームは不明として扱う。
    private func proposedOperation() -> FolderDropOperation {
        let modifiers = NSEvent.modifierFlags
        let option = modifiers.contains(.option)
        let command = modifiers.contains(.command)
        guard let source = DragState.shared.source() else {
            return FolderDropOperation.resolve(
                sources: [], target: targetFolder.url, sameVolume: nil, option: option, command: command)
        }
        let sources = FolderDropOperation.internalSources(
            dragged: source, selected: viewModel.selectedFiles.map(\.url))
        return FolderDropOperation.resolve(
            sources: sources, target: targetFolder.url,
            // 全部が行き先と同じボリュームのときだけ移動にする。
            sameVolume: FolderDropOperation.sameVolume(
                sources: Array(Set(sources.map { $0.deletingLastPathComponent() })), target: targetFolder.url),
            option: option, command: command)
    }

    func performDrop(info: DropInfo) -> Bool {
        let internalOperation = DragState.shared.source() != nil ? proposedOperation() : nil
        if internalOperation == .forbidden {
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
        let option = modifiers.contains(.option)
        let command = modifiers.contains(.command)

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

                // カーソルの判定（dropUpdated）と同じ結果を使う。内部のドラッグは同じ規則を再計算し、
                // 外部のドラッグはボリューム不明（コピー、⌘で移動）。自分自身・下位・親は何もしない。
                let operation: FolderDropOperation
                if let internalOperation {
                    operation = internalOperation
                } else {
                    operation = FolderDropOperation.resolve(
                        sources: itemsToProcess.map(\.url), target: targetFolder.url,
                        sameVolume: nil, option: option, command: command)
                }

                print("DEBUG: performDrop Action: \(operation) for \(itemsToProcess.count) items")

                // 確認のダイアログは、ドラッグが終わってから出す（`AfterDragEnds` の説明を参照）。
                await MainActor.run {
                    AfterDragEnds.run {
                        switch operation {
                        case .copy:
                            viewModel.requestCopyFiles(itemsToProcess, to: targetFolder.url)
                        case .move:
                            viewModel.requestMoveFiles(itemsToProcess, to: targetFolder.url)
                        case .forbidden:
                            break
                        }
                    }
                }
            }
        }
        return true
    }
}
