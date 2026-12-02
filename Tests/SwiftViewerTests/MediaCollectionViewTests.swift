import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// AppKit の一覧（`MediaCollectionView`）の選択・右クリックメニュー・セル表示・幅への追従。
@MainActor
final class MediaCollectionViewTests: XCTestCase {
    private func makeHost(list: Bool = false, width: CGFloat = 900)
        -> (MainViewModel, NSWindow, NSView, MediaCollectionNSView) {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "showMediaAsList")
        defaults.set(list, forKey: "showMediaAsList")
        addTeardownBlock {
            if let original { defaults.set(original, forKey: "showMediaAsList") }
            else { defaults.removeObject(forKey: "showMediaAsList") }
        }
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.thumbnailSize = 100
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MediaCollection-\(UUID())")
        model.fileItems = (0..<40).map { index in
            FileItem(url: directory.appendingPathComponent(String(format: "photo-%03d.jpg", index)),
                     isDirectory: false, colorLabel: index == 1 ? "Red" : nil, isFavorite: index == 2,
                     flagStatus: index == 3 ? 1 : 0, rating: index == 1 ? 3 : nil)
        }
        let host = NSHostingView(rootView: GridView(viewModel: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        settle(host)
        let collection = try! XCTUnwrap(Self.find(MediaCollectionNSView.self, in: host))
        return (model, window, host, collection)
    }

    private func settle(_ host: NSView) {
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews { if let found = find(type, in: subview) { return found } }
        return nil
    }

    func testClickSelectionFollowsModifiers() throws {
        let (model, _, host, collection) = makeHost()
        let interaction = try XCTUnwrap(collection.interaction)
        interaction.select(index: 4, modifiers: [])
        XCTAssertEqual(model.currentFile?.id, model.fileItems[4].id)
        interaction.select(index: 6, modifiers: .command)
        XCTAssertTrue(model.selectedFiles.contains(model.fileItems[4]))
        XCTAssertTrue(model.selectedFiles.contains(model.fileItems[6]))
        interaction.select(index: 9, modifiers: .shift)
        XCTAssertTrue(model.selectedFiles.contains(model.fileItems[8]))
        settle(host)

        // 選択中のセルは選択状態で描かれる。
        let selected = try XCTUnwrap(collection.item(at: IndexPath(item: 6, section: 0)) as? MediaGridItem)
        XCTAssertEqual(selected.cellView.state?.isSelected, true)
        let other = try XCTUnwrap(collection.item(at: IndexPath(item: 0, section: 0)) as? MediaGridItem)
        XCTAssertEqual(other.cellView.state?.isSelected, false)
    }

    func testCellShowsRatingLabelFlagAndFavorite() throws {
        let (_, _, _, collection) = makeHost()
        let labeled = try XCTUnwrap(collection.item(at: IndexPath(item: 1, section: 0)) as? MediaGridItem)
        XCTAssertEqual(labeled.cellView.state?.rating, 3)
        XCTAssertEqual(labeled.cellView.state?.colorLabel, .systemRed)
        let favorite = try XCTUnwrap(collection.item(at: IndexPath(item: 2, section: 0)) as? MediaGridItem)
        XCTAssertEqual(favorite.cellView.state?.isFavorite, true)
        let flagged = try XCTUnwrap(collection.item(at: IndexPath(item: 3, section: 0)) as? MediaGridItem)
        XCTAssertEqual(flagged.cellView.state?.flagStatus, 1)
        XCTAssertEqual(flagged.cellView.state?.name, "photo-003.jpg")
    }

    func testContextMenuMatchesFolderMode() throws {
        let (model, _, _, collection) = makeHost()
        model.appMode = .folders
        let menu = try XCTUnwrap(collection.interaction?.menu(at: 0))
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles.count, 4)
        XCTAssertTrue(titles.contains("パスをコピー"))
        XCTAssertTrue(titles.contains("Finderで表示"))
    }

    func testColumnsFollowWidthEveryLayout() throws {
        let (model, window, host, collection) = makeHost(width: 900)
        let wide = model.gridColumnsCount
        XCTAssertEqual(wide, GridViewContent.columnsCount(width: collection.enclosingScrollView!.frame.width,
                                                          thumbnailSize: 100))
        window.setContentSize(NSSize(width: 600, height: 700))
        host.layoutSubtreeIfNeeded()
        collection.layoutSubtreeIfNeeded()
        // 先送りせず、その場で列数が変わる。
        XCTAssertLessThan(model.gridColumnsCount, wide)
        XCTAssertEqual(model.gridColumnsCount,
                       GridViewContent.columnsCount(width: collection.enclosingScrollView!.frame.width,
                                                    thumbnailSize: 100))
    }

    func testListModeUsesOneColumnRows() throws {
        let (model, _, _, collection) = makeHost(list: true)
        XCTAssertEqual(model.gridColumnsCount, 1)
        let first = try XCTUnwrap(collection.item(at: IndexPath(item: 0, section: 0)))
        XCTAssertEqual(first.view.frame.height, MediaListMetrics.rowHeight, accuracy: 0.5)
    }
}
