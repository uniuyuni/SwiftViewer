import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// リスト表示の列（見出しとのずれ・横スクロール・幅の変更と保存）、幅が変わったときのカレントの位置、
/// ダブルクリックでのサイドバーの開閉、サイドバー幅とウインドウの大きさの保存。
@MainActor
final class ListColumnsAndLayoutTests: XCTestCase {
    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews { if let found = find(type, in: subview) { return found } }
        return nil
    }

    private func makeHost(list: Bool, width: CGFloat, count: Int = 60)
        -> (MainViewModel, NSWindow, NSView, MediaCollectionNSView) {
        preserveUserDefaults(selectionDefaultsKeys + ["showMediaAsList", MediaListColumnLayout.defaultsKey], in: self)
        UserDefaults.standard.set(list, forKey: "showMediaAsList")
        // 共有の列幅を既定に戻し、テストの後も戻す。
        let columns = MediaListColumnLayout.shared
        let saved = MediaListColumn.allCases.map { ($0, columns.width(of: $0)) }
        for column in MediaListColumn.allCases { columns.setWidth(column.defaultWidth, for: column) }
        addTeardownBlock { @MainActor in for (column, width) in saved { columns.setWidth(width, for: column) } }

        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.thumbnailSize = 100
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ListColumns-\(UUID())")
        model.fileItems = (0..<count).map { index in
            FileItem(url: directory.appendingPathComponent(String(format: "photo-%03d.jpg", index)),
                     isDirectory: false, colorLabel: index == 1 ? "Red" : nil, isFavorite: index == 2,
                     flagStatus: index == 3 ? 1 : 0, fileSize: 12_345_678, rating: index == 1 ? 3 : nil)
        }
        let host = NSHostingView(rootView: GridView(viewModel: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        waitForLayoutToSettle(host)
        return (model, window, host, find(MediaCollectionNSView.self, in: host)!)
    }

    func testListHeaderAndRowsShareWidthAndScrollHorizontallyWhenNarrow() throws {
        let (_, window, host, collection) = makeHost(list: true, width: 420)
        let clip = try XCTUnwrap(collection.enclosingScrollView?.contentView)
        let needed = MediaListColumnLayout.shared.contentWidth
        XCTAssertGreaterThan(needed, clip.bounds.width, "前提：列の合計がペインより広い")
        XCTAssertGreaterThanOrEqual(collection.frame.width, needed, "隠れた列は横にスクロールすれば見える")

        let header = try XCTUnwrap(collection.supplementaryView(
            forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 0)))
        let row = try XCTUnwrap(collection.item(at: IndexPath(item: 0, section: 0)))
        XCTAssertEqual(header.frame.width, row.view.frame.width, accuracy: 0.5, "見出しと行は同じ幅（列の位置がそろう）")
        XCTAssertEqual(row.view.frame.minY, MediaListMetrics.headerHeight, accuracy: 0.5, "1行目は見出しの下")

        // 広げたら、行は新しい幅に合わせて1列に並ぶ（以前は前の幅のまま2列に並んでいた）。
        window.setContentSize(NSSize(width: 1000, height: 600))
        waitForLayoutToSettle(host)
        XCTAssertEqual(collection.frame.width, clip.bounds.width, accuracy: 0.5)
        let first = try XCTUnwrap(collection.item(at: IndexPath(item: 0, section: 0))).view.frame
        let second = try XCTUnwrap(collection.item(at: IndexPath(item: 1, section: 0))).view.frame
        XCTAssertEqual(first.width, clip.bounds.width, accuracy: 0.5)
        XCTAssertEqual(second.minX, 0, accuracy: 0.5)
        XCTAssertEqual(second.minY, first.maxY, accuracy: 0.5)

        // 縦にスクロールしても見出しは上端に残る。
        clip.scroll(to: NSPoint(x: 0, y: 400))
        collection.enclosingScrollView?.reflectScrolledClipView(clip)
        waitForLayoutToSettle(host)
        let pinned = try XCTUnwrap(collection.supplementaryView(
            forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 0)))
        XCTAssertEqual(pinned.frame.minY, clip.bounds.minY, accuracy: 0.5)
    }

    func testClickingHeaderInsideListSorts() throws {
        let (model, window, host, collection) = makeHost(list: true, width: 900)
        window.makeKeyAndOrderFront(nil)
        waitForLayoutToSettle(host)
        let header = try XCTUnwrap(collection.supplementaryView(
            forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 0)))
        let columns = MediaListColumnLayout.shared
        // 「サイズ」列の中央（左の余白＋サムネイル＋ファイル名＋間隔2つ＋サイズの半分）。
        let x = MediaListColumnLayout.horizontalPadding + columns.width(of: .thumbnail) + columns.width(of: .name)
            + MediaListColumnLayout.spacing * 2 + columns.width(of: .size) / 2
        let location = header.convert(NSPoint(x: x, y: header.bounds.midY), to: nil)
        XCTAssertNotEqual(model.sortOption, .size)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        waitForLayoutToSettle(host)
        XCTAssertEqual(model.sortOption, .size, "一覧の中に置いた見出しのボタンも押せる")
    }

    func testSwitchingBackToGridDropsListWidth() throws {
        let (_, _, host, collection) = makeHost(list: true, width: 420)
        let clip = try XCTUnwrap(collection.enclosingScrollView?.contentView)
        XCTAssertGreaterThan(collection.frame.width, clip.bounds.width)
        UserDefaults.standard.set(false, forKey: "showMediaAsList")
        waitForLayoutToSettle(host)
        XCTAssertEqual(collection.frame.width, clip.bounds.width, accuracy: 0.5, "グリッドは横にはみ出さない")
    }

    func testColumnWidthChangeIsSavedAndWidensContent() throws {
        let (_, _, host, collection) = makeHost(list: true, width: 420)
        let columns = MediaListColumnLayout.shared
        let before = collection.frame.width
        columns.setWidth(400, for: .name)
        waitForLayoutToSettle(host)
        XCTAssertEqual(collection.frame.width, before + 400 - MediaListColumn.name.defaultWidth, accuracy: 0.5)
        let saved = try XCTUnwrap(UserDefaults.standard.dictionary(forKey: MediaListColumnLayout.defaultsKey) as? [String: Double])
        XCTAssertEqual(saved["name"], 400)
        XCTAssertEqual(MediaListColumnLayout().width(of: .name), 400, "次に起動したときも同じ幅")
        columns.setWidth(5, for: .size)
        XCTAssertEqual(columns.width(of: .size), MediaListColumn.size.widthRange.lowerBound, "狭くしすぎない")
        columns.setWidth(10, for: .thumbnail)
        XCTAssertEqual(columns.width(of: .thumbnail), 28, "サムネイルの列は固定")
    }

    func testCurrentItemStaysVisibleWhenWidthChanges() throws {
        let (model, window, host, collection) = makeHost(list: false, width: 1000, count: 300)
        let clip = try XCTUnwrap(collection.enclosingScrollView?.contentView)
        model.selectFile(model.fileItems[150])
        waitForLayoutToSettle(host)
        collection.scrollToItems(at: [IndexPath(item: 150, section: 0)], scrollPosition: .centeredVertically)
        waitForLayoutToSettle(host)
        func currentFrame() throws -> NSRect {
            try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 150, section: 0))?.frame)
        }
        let offset = try currentFrame().minY - clip.bounds.minY
        XCTAssertTrue(clip.bounds.contains(try currentFrame()))
        for width in [620.0, 1300, 500, 900] {
            window.setContentSize(NSSize(width: width, height: 600))
            waitForLayoutToSettle(host)
            let frame = try currentFrame()
            XCTAssertTrue(clip.bounds.contains(frame), "幅 \(width) でもカレントが見えている")
            XCTAssertEqual(frame.minY - clip.bounds.minY, offset, accuracy: 1, "幅 \(width) で同じ高さに残る")
        }
        model.thumbnailSize = 180
        waitForLayoutToSettle(host)
        XCTAssertTrue(clip.bounds.contains(try currentFrame()), "サムネイルを大きくしても見えている")
    }

    func testDoubleClickTogglesSidebarOnlyInFilesOnlyMode() throws {
        preserveUserDefaults(selectionDefaultsKeys + ["filesOnlyWithSidebar"], in: self)
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        let item = FileItem(url: URL(fileURLWithPath: "/tmp/double-click.jpg"), isDirectory: false)
        model.fileItems = [item]
        model.columnVisibility = .all

        UserDefaults.standard.set(false, forKey: "filesOnlyWithSidebar")
        model.activateItem(item)
        XCTAssertNotEqual(model.columnVisibility, .detailOnly, "プレビューも出す表示では何もしない")

        UserDefaults.standard.set(true, forKey: "filesOnlyWithSidebar")
        model.activateItem(item)
        XCTAssertEqual(model.columnVisibility, .detailOnly, "ファイル一覧のみの表示では、サイドバーを閉じてプレビューのある表示に移る")
        XCTAssertEqual(model.currentFile?.id, item.id)

        model.activateItem(item)
        XCTAssertEqual(model.columnVisibility, .all, "プレビューのある表示からはツリー表示に戻る")

        model.isFullScreen = true
        model.activateItem(item)
        XCTAssertEqual(model.columnVisibility, .all, "全画面では切り替えない")
    }

    func testGridDoubleClickActivatesItem() throws {
        let (model, window, _, collection) = makeHost(list: false, width: 900)
        preserveUserDefaults(["filesOnlyWithSidebar"], in: self)
        UserDefaults.standard.set(true, forKey: "filesOnlyWithSidebar")
        model.columnVisibility = .all
        let view = try XCTUnwrap(collection.item(at: IndexPath(item: 4, section: 0))).view
        let location = collection.convert(NSPoint(x: view.frame.midX, y: view.frame.midY), to: nil)
        for clicks in [1, 2] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)))
            }
            if clicks == 1 { XCTAssertEqual(model.columnVisibility, .all, "1回のクリックでは閉じない") }
        }
        XCTAssertEqual(model.currentFile?.id, model.fileItems[4].id)
        XCTAssertEqual(model.columnVisibility, .detailOnly)
    }

    func testMainWindowFrameIsRestored() throws {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: MainWindowFrame.defaultsKey)
        addTeardownBlock {
            if let original { defaults.set(original, forKey: MainWindowFrame.defaultsKey) }
            else { defaults.removeObject(forKey: MainWindowFrame.defaultsKey) }
        }
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 900, height: 600),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        defaults.removeObject(forKey: MainWindowFrame.defaultsKey)
        let first = makeWindow()
        XCTAssertTrue(MainWindowFrame.attach(first))
        first.setFrame(NSRect(x: 120, y: 80, width: 1111, height: 666), display: false)
        first.saveFrame(usingName: MainWindowFrame.autosaveName)
        let size = first.frame.size
        first.setFrameAutosaveName("")

        let second = makeWindow()
        XCTAssertTrue(MainWindowFrame.attach(second))
        XCTAssertEqual(second.frame.size, size, "次に開いたウインドウは前回の大きさ")
        second.setFrameAutosaveName("")
    }
}
