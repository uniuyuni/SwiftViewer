import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

/// 詳細コピーのファイル一覧：本体と同じ部品で並べ、同じ規則で選び、見えていない分を先に作る。
@MainActor
final class AdvancedCopyFileGridTests: XCTestCase {
    private func makeImages(count: Int) throws -> [FileItem] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AdvCopyGrid-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try (0..<count).map { index in
            context.setFillColor(CGColor(red: CGFloat(index % 5) / 4, green: 0.4, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            let url = directory.appendingPathComponent(String(format: "img-%03d.jpg", index))
            let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(output))
            return FileItem(url: url, isDirectory: false)
        }
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews { if let found = find(type, in: subview) { return found } }
        return nil
    }

    func testGridUsesMainSelectionRulesAndLoadsThumbnails() throws {
        let model = AdvancedCopyViewModel(loadsFolders: false)
        model.thumbnailSize = 100
        model.files = try makeImages(count: 60)
        model.selectedFileIDs = Set(model.files.map(\.id))

        let host = NSHostingView(rootView: AdvancedCopyFileGrid(viewModel: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        waitForLayoutToSettle(host)

        let collection = try XCTUnwrap(find(MediaCollectionNSView.self, in: host))
        XCTAssertGreaterThan(model.gridColumnsCount, 1, "実際に並んだ列数が上下キーの移動量になる")
        let interaction = try XCTUnwrap(collection.interaction)

        // 読み込み直後は全件がコピー対象。一覧の操作は本体の選択と同じ規則で「外す」ファイルを選ぶ。
        let all = Set(model.files.map(\.id))
        func excluded() -> [Int] {
            model.files.indices.filter { !model.selectedFileIDs.contains(model.files[$0].id) }
        }
        interaction.select(index: 4, modifiers: [])
        XCTAssertEqual(excluded(), [4], "クリックで外す")
        XCTAssertEqual(model.currentFileID, model.files[4].id)
        interaction.select(index: 9, modifiers: [])
        XCTAssertEqual(excluded(), [4, 9], "続けてクリックすると外すものが増える")
        interaction.select(index: 12, modifiers: .shift)
        XCTAssertEqual(excluded(), [4, 9, 10, 11, 12], "⇧は直前と同じ向き（外す）で範囲")
        interaction.select(index: 4, modifiers: [])
        XCTAssertEqual(excluded(), [9, 10, 11, 12], "外したものをクリックすると戻る")
        interaction.select(index: 2, modifiers: .shift)
        XCTAssertEqual(excluded(), [9, 10, 11, 12], "戻した後の⇧は範囲を戻す")
        interaction.select(index: 10, modifiers: .command)
        XCTAssertEqual(excluded(), [9, 11, 12], "⌘もクリックと同じ")
        model.moveSelection(offset: 1, modifier: .none)
        XCTAssertEqual(excluded(), [9, 11, 12], "矢印キーだけならカーソルが動くだけ")
        XCTAssertEqual(model.currentFileID, model.files[11].id)
        model.moveSelection(offset: 1, modifier: .toggle)
        XCTAssertEqual(excluded(), [9, 11], "⌘＋矢印は移動先を切り替える")
        model.moveSelection(offset: model.gridColumnsCount, modifier: .extend)
        XCTAssertEqual(excluded(), [9, 11], "⌘＋矢印で戻した後の⇧＋矢印は範囲を戻す")

        // スペースはカーソルの画像をクリックしたのと同じ（矢印キーで動かしてから外す）。
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: " ",
                                         charactersIgnoringModifiers: " ", isARepeat: false, keyCode: code)!
            return AdvancedCopyView.handleListKey(event, viewModel: model)
        }
        let before = excluded()
        let cursor = try XCTUnwrap(model.currentFileID.flatMap { id in model.files.firstIndex { $0.id == id } })
        XCTAssertTrue(key(124), "右キー")
        XCTAssertEqual(excluded(), before, "矢印だけでは変わらない")
        XCTAssertTrue(key(49), "スペース")
        XCTAssertEqual(Set(excluded()), Set(before).symmetricDifference([cursor + 1]), "スペースでカーソルの画像を切り替える")
        XCTAssertTrue(key(49))
        XCTAssertEqual(excluded(), before, "もう一度押すと戻る")

        // ⌘A：1件でも外れていれば全件をコピー対象に、全件対象なら全件外す。
        model.selectAllFiles()
        XCTAssertEqual(model.selectedFileIDs, all)
        model.selectAllFiles()
        XCTAssertTrue(model.selectedFileIDs.isEmpty)
        model.selectAllFiles()
        XCTAssertEqual(model.selectedFileIDs, all)
        interaction.select(index: 2, modifiers: [])
        XCTAssertEqual(excluded(), [2])

        // 見えているセルにサムネイルが入る。
        let deadline = Date().addingTimeInterval(20)
        func loadedCells() -> Int {
            collection.indexPathsForVisibleItems().compactMap {
                (collection.item(at: $0) as? MediaGridItem)?.cellView.thumbnail
            }.count
        }
        while loadedCells() < collection.indexPathsForVisibleItems().count, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(loadedCells(), collection.indexPathsForVisibleItems().count)
        XCTAssertTrue(collection.indexPathsForVisibleItems().count < model.files.count, "一部だけが見えている")

        waitForLayoutToSettle(host)
        let states = collection.indexPathsForVisibleItems().sorted().compactMap {
            (collection.item(at: $0) as? MediaGridItem)?.cellView.state
        }
        XCTAssertEqual(states.filter(\.isSelected).map(\.name).sorted(),
                       model.files.filter { model.selectedFileIDs.contains($0.id) }.map(\.name)
                           .filter { name in states.contains { $0.name == name } }.sorted(),
                       "選択の表示が選択と一致する")
        XCTAssertEqual(states.filter(\.isCurrent).map(\.name),
                       model.files.filter { $0.id == model.currentFileID }.map(\.name)
                           .filter { name in states.contains { $0.name == name } })

        if let path = ProcessInfo.processInfo.environment["ADVCOPY_GRID_SNAPSHOT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    func testDestinationRowShowsFilesToCopyLeftOfCheckbox() throws {
        let url = URL(fileURLWithPath: "/tmp/AdvCopyDest/2026-12-01").standardizedFileURL
        let folder = FileItem(url: url, isDirectory: true, isAvailable: false)
        let view = SimpleFolderTreeView(
            rootFolders: [folder], selectedFolder: .constant(nil), expandedFolders: .constant([]),
            virtualFolderEnabledStates: [url: true], virtualFolderCopyCounts: [url: 12],
            onToggleVirtualFolder: { _ in })
        let host = NSHostingView(rootView: view.frame(width: 300, height: 60))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        waitForLayoutToSettle(host)
        if let path = ProcessInfo.processInfo.environment["ADVCOPY_ROW_SNAPSHOT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
