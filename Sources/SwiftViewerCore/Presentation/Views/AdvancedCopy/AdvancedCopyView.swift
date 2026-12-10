import SwiftUI

public struct AdvancedCopyView: View {
    @StateObject private var viewModel = AdvancedCopyViewModel()
    // Round 34 Fix: Removed @FetchRequest to prevent crash
    
    public init() {}
    
    @Environment(\.dismiss) private var dismiss
    
    public var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()
            
            HSplitView {
                leftPane
                    .frame(minWidth: 200)
                
                middlePane
                    .frame(minWidth: 300, maxWidth: .infinity)
                
                rightPane
                    .frame(minWidth: 250)
            }
            
            Divider()
            footerView
        }
        .onAppear {
            viewModel.refresh()
        }
        .frame(minWidth: 900, minHeight: 600)
        .task {
            await viewModel.loadRootFolders()
        }
        // Trigger preview updates explicitly when options change
        .onChange(of: viewModel.organizeIntoFolders) { _, _ in viewModel.updatePreview() }
        .onChange(of: viewModel.folderLevels) { _, _ in viewModel.updatePreview() }
        .onChange(of: viewModel.splitEvents) { _, _ in viewModel.updatePreview() }
        .onChange(of: viewModel.eventSplitGap) { _, _ in viewModel.updatePreview() }
        .onChange(of: viewModel.dateFormat) { _, _ in viewModel.updatePreview() }
        .background(WindowAccessor { window in
            if let window = window {
                viewModel.setWindow(window)
                windowRef.window = window
            }
        })
        .onAppear {
            // 矢印キーでカーソルを動かし、スペースでカーソルの画像を外す／戻す（ほかの画面のキーには触れない）。
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [windowRef, viewModel] event in
                guard let window = windowRef.window, event.window === window,
                      MainActor.assumeIsolated({ Self.handleListKey(event, viewModel: viewModel) })
                else { return event }
                return nil
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    private final class WindowRef { weak var window: NSWindow? }
    @State private var windowRef = WindowRef()
    @State private var keyMonitor: Any?

    /// 矢印キー・スペースを扱ったら true。⌥・⌃付きと、文字を入力中の欄があるときは扱わない。
    @MainActor
    static func handleListKey(_ event: NSEvent, viewModel: AdvancedCopyViewModel) -> Bool {
        guard event.modifierFlags.intersection([.option, .control]).isEmpty,
              !(event.window?.firstResponder is NSText) else { return false }
        let modifier = ListSelectionModifier(event.modifierFlags)
        let columns = max(1, viewModel.gridColumnsCount)
        switch event.keyCode {
        case 123: viewModel.moveSelection(offset: -1, modifier: modifier)
        case 124: viewModel.moveSelection(offset: 1, modifier: modifier)
        case 125: viewModel.moveSelection(offset: columns, modifier: modifier)
        case 126: viewModel.moveSelection(offset: -columns, modifier: modifier)
        case 49:
            // スペースはカーソルの画像をクリックしたのと同じ（⇧・⌘付きも）。本体のスペース（クイックルック）とは別。
            guard let id = viewModel.currentFileID else { return false }
            viewModel.select(id: id, modifier: modifier)
        default: return false
        }
        return true
    }
    
    private var headerView: some View {
        HStack {
            Text("Advanced Copy")
                .font(.headline)
            Spacer()
        }
        .padding()
        .background(Color(nsColor: .windowBackgroundColor))
    }
    
    private var leftPane: some View {
        VStack {
            // 「下位フォルダを含める」はツリーの上、見出しの右端に置く（ツリーの高さを削らない）。
            HStack {
                Text("Source")
                    .font(.subheadline)
                Spacer()
                Toggle("Include Subfolders", isOn: $viewModel.includeSubfolders)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Include files in subfolders")
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            // メイン画面と同じフォルダツリー。行を押すとコピー元にする。
            FolderTreeOutlineView(
                model: viewModel.sourceTree, actions: treeActions { viewModel.selectedSourceFolder = $0 },
                isInSidebar: false)
        }
    }
    
    private var middlePane: some View {
        VStack {
            HStack {
                Text("Files (\(viewModel.files.count))")
                    .font(.headline)
                
                Spacer()
                
                // Thumbnail Size Slider
                Image(systemName: "photo")
                    .font(.caption)
                Slider(value: $viewModel.thumbnailSize, in: 50...300)
                    .frame(width: 100)
                Image(systemName: "photo.fill")
                    .font(.caption)
            }
            .padding(.top)
            .padding(.horizontal)
            
            // 本体のグリッドと同じ部品で並べる（サムネイルの読み込み・選択の規則を揃える）。
            AdvancedCopyFileGrid(viewModel: viewModel)

            Divider()
            fileStatusBar
        }
        .overlay {
            if viewModel.isLoading {
                ZStack {
                    Color.black.opacity(0.3)
                    VStack {
                        ProgressView()
                            .controlSize(.large)
                        Text(viewModel.processingStage)
                            .foregroundStyle(.white)
                            .padding(.top, 8)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                    .cornerRadius(12)
                }
            }
        }
    }
    
    /// ファイル一覧の下のステータスバー（選択中＝コピーするファイル数と、一覧の総数）。
    private var fileStatusBar: some View {
        HStack {
            Text("\(viewModel.selectedFileIDs.count) of \(viewModel.files.count) selected")
                .monospacedDigit()
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 22)
    }

    /// 詳細コピーのツリーの操作：行を押すと選び、右クリックは「New Folder...」だけ（従来どおり）。
    /// 行のドラッグ・ドロップはしない。コピー先の日付フォルダのチェックで、そこへ入るファイルをまとめて外す／戻す。
    private func treeActions(select: @escaping (URL) -> Void) -> FolderTreeActions {
        let viewModel = viewModel
        return FolderTreeActions(
            open: { select($0.url) },
            createFolder: { viewModel.createFolder(at: $0, name: $1) },
            toggleAccessory: { viewModel.toggleVirtualFolder($0) })
    }

    private var rightPane: some View {
        VStack {
            Text("Destination")
                .font(.subheadline)
                .padding(.top, 8)
            
            if viewModel.isLoading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Updating Preview...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 4)
            }
            
            // 予定の日付フォルダ（まだ無いものは灰色、既にあるものは赤）を混ぜて出し、チェックとコピーする数を付ける。
            FolderTreeOutlineView(
                model: viewModel.destinationTree, actions: treeActions { viewModel.selectedDestinationFolder = $0 },
                isInSidebar: false)
            
            Divider()
            
            // Options
            VStack(alignment: .leading, spacing: 12) {
                Text("Options").font(.headline)
                
                Toggle("Add to Catalog", isOn: $viewModel.addToCatalog)
                    .disabled(viewModel.catalogs.isEmpty)
                
                if viewModel.catalogs.isEmpty {
                    Text("No catalogs available")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                
                if viewModel.addToCatalog {
                    Picker("Select Catalog", selection: $viewModel.selectedCatalog) {
                        Text("Select...").tag(nil as Catalog?)
                        ForEach(viewModel.catalogs) { catalog in
                            Text(catalog.name ?? "Untitled").tag(catalog as Catalog?)
                        }
                    }
                    .labelsHidden()
                    
                    Button("Unselect existing files") {
                        viewModel.unselectExistingFiles()
                    }
                    .disabled(viewModel.selectedDestinationFolder == nil)
                }
                
                // Hidden Select All Shortcut
                Button("Select All") {
                    viewModel.selectAllFiles()
                }
                .keyboardShortcut("a", modifiers: .command)
                .hidden()
                
                Divider()
                
                // フォルダ分け：入れた段だけが、この並びの順に階層になる（docs/advanced-copy-folder-split.md）。
                Toggle("Organize into Folders", isOn: $viewModel.organizeIntoFolders)

                if viewModel.organizeIntoFolders {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(AdvancedCopyPlanner.Level.allCases, id: \.self) { level in
                            Toggle(level.title, isOn: levelBinding(level))
                        }
                        if viewModel.folderLevels.contains(.date) {
                            Toggle("Split events", isOn: $viewModel.splitEvents)
                                .padding(.leading)
                            if viewModel.splitEvents {
                                Stepper("Gap: \(viewModel.eventSplitGap) min", value: $viewModel.eventSplitGap, in: 1...1440)
                                    .padding(.leading, 40)
                            }
                        }
                    }
                    .padding(.leading)
                }
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }
    
    private func levelBinding(_ level: AdvancedCopyPlanner.Level) -> Binding<Bool> {
        Binding(
            get: { viewModel.folderLevels.contains(level) },
            set: { isOn in
                if isOn { viewModel.folderLevels.insert(level) } else { viewModel.folderLevels.remove(level) }
            })
    }

    private var footerView: some View {
        HStack {
            Button("Close") {
                viewModel.closeWindow()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(viewModel.isCopying)
            
            Spacer()
            
            Text(viewModel.statusMessage)
                .foregroundStyle(.secondary)
            
            if viewModel.isCopying {
                ProgressView(value: viewModel.copyProgress)
                    .frame(width: 100)
            }
            
            Button("Copy") {
                viewModel.performCopy()
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.isCopying || viewModel.selectedFileIDs.isEmpty || viewModel.selectedDestinationFolder == nil)
        }
        .padding()
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
