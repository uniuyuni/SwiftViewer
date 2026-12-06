import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// 範囲選択の規則（起点・確定済みの選択・追加／解除モード）。
@MainActor
final class RangeSelectionTests: XCTestCase {
    private func makeModel(count: Int = 40) -> MainViewModel {
        preserveUserDefaults(selectionDefaultsKeys, in: self)
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Range-\(UUID())")
        model.fileItems = (0..<count).map {
            FileItem(url: directory.appendingPathComponent("photo-\($0).jpg"), isDirectory: false)
        }
        return model
    }

    private func selected(_ model: MainViewModel) -> [Int] {
        model.selectedFiles.compactMap { model.fileItems.firstIndex(of: $0) }.sorted()
    }

    private func current(_ model: MainViewModel) -> Int? {
        model.currentFile.flatMap { model.fileItems.firstIndex(of: $0) }
    }

    func testShiftRangeShrinksLikeFinder() {
        let model = makeModel()
        model.select(model.fileItems[2], modifier: .none)
        model.select(model.fileItems[6], modifier: .extend)
        XCTAssertEqual(selected(model), Array(2...6))
        model.select(model.fileItems[4], modifier: .extend)
        XCTAssertEqual(selected(model), Array(2...4), "戻ると縮む")
        model.select(model.fileItems[0], modifier: .extend)
        XCTAssertEqual(selected(model), Array(0...2), "起点の反対側へも")
        XCTAssertEqual(current(model), 0)
        XCTAssertEqual(model.selectionAnchor, model.fileItems[2], "起点は動かない")
    }

    func testChangingLabelKeepsAnchorSoShiftStillShrinks() {
        let model = makeModel()
        model.select(model.fileItems[2], modifier: .none)
        model.select(model.fileItems[6], modifier: .extend)
        model.updateColorLabel(for: Array(model.selectedFiles), label: "Red")
        XCTAssertEqual(selected(model), Array(2...6), "ラベルを付けても選択は同じ")
        XCTAssertEqual(model.selectionAnchor?.id, model.fileItems[2].id, "起点は動かない")
        model.select(model.fileItems[4], modifier: .extend)
        XCTAssertEqual(selected(model), Array(2...4), "ラベルを付けた後も⇧で戻ると縮む")
    }

    func testChangingLabelKeepsRemoveMode() {
        let model = makeModel()
        model.select(model.fileItems[2], modifier: .none)
        model.select(model.fileItems[8], modifier: .extend)
        model.select(model.fileItems[4], modifier: .toggle)
        model.updateColorLabel(for: Array(model.selectedFiles), label: "Blue")
        model.select(model.fileItems[6], modifier: .extend)
        XCTAssertEqual(selected(model), [2, 3, 7, 8], "解除モードのまま")
    }

    func testCommandDeselectThenShiftRemovesRangeAndCanGrowBack() {
        let model = makeModel()
        model.select(model.fileItems[2], modifier: .none)
        model.select(model.fileItems[8], modifier: .extend)
        model.select(model.fileItems[4], modifier: .toggle)
        XCTAssertEqual(selected(model), [2, 3, 5, 6, 7, 8])
        XCTAssertEqual(current(model), 4, "外した画像がカレント（詳細ペインはその画像）")
        model.select(model.fileItems[6], modifier: .extend)
        XCTAssertEqual(selected(model), [2, 3, 7, 8], "⌘で外した後の⇧は範囲で解除")
        model.select(model.fileItems[5], modifier: .extend)
        XCTAssertEqual(selected(model), [2, 3, 6, 7, 8], "解除の範囲も戻れば縮む")
        model.select(model.fileItems[2], modifier: .extend)
        XCTAssertEqual(selected(model), [5, 6, 7, 8], "起点の反対側も解除")
    }

    func testCommandAddKeepsEarlierSelectionAndOverlapStaysSelected() {
        let model = makeModel()
        model.select(model.fileItems[2], modifier: .none)
        model.select(model.fileItems[8], modifier: .extend)
        model.select(model.fileItems[10], modifier: .toggle)
        XCTAssertEqual(selected(model), Array(2...8) + [10])
        model.select(model.fileItems[6], modifier: .extend)
        XCTAssertEqual(selected(model), Array(2...10), "重なった部分も選ばれたまま")
        model.select(model.fileItems[12], modifier: .extend)
        XCTAssertEqual(selected(model), Array(2...8) + [10, 11, 12], "前の選択は変わらない")
    }

    func testPlainClickAndArrowResetAndShiftWinsOverCommand() {
        let model = makeModel()
        model.select(model.fileItems[2], modifier: .none)
        model.select(model.fileItems[5], modifier: .extend)
        model.select(model.fileItems[20], modifier: .none)
        XCTAssertEqual(selected(model), [20])
        XCTAssertEqual(model.selectionAnchor, model.fileItems[20])
        model.moveRight()
        XCTAssertEqual(selected(model), [21], "矢印キーでもリセット")
        XCTAssertEqual(model.selectionAnchor, model.fileItems[21])
        XCTAssertEqual(MainViewModel.SelectionModifier([.shift, .command]), .extend, "⇧と⌘なら⇧")
        model.moveRight(.extend)
        model.moveRight(.extend)
        XCTAssertEqual(selected(model), [21, 22, 23], "⇧＋矢印")
        model.moveLeft(.extend)
        XCTAssertEqual(selected(model), [21, 22], "⇧＋矢印で戻ると縮む")
        model.moveRight(.toggle)
        XCTAssertEqual(selected(model), [21, 22, 23], "⌘＋矢印は移動先を⌘クリック")
        model.moveRight(.toggle)
        XCTAssertEqual(selected(model), [21, 22, 23, 24])
        model.moveLeft(.toggle)
        XCTAssertEqual(selected(model), [21, 22, 24], "⌘＋矢印で選択済みへ戻ると外す")
        XCTAssertEqual(current(model), 23)
    }

    func testSelectAllBecomesBaseForNextShiftRange() {
        let model = makeModel(count: 10)
        model.select(model.fileItems[3], modifier: .none)
        model.selectAll()
        model.select(model.fileItems[5], modifier: .toggle)
        XCTAssertEqual(selected(model), [0, 1, 2, 3, 4, 6, 7, 8, 9])
        model.select(model.fileItems[7], modifier: .extend)
        XCTAssertEqual(selected(model), [0, 1, 2, 3, 4, 8, 9])
    }
}

/// 実際のマウス・キー入力での範囲選択とカレント表示。
@MainActor
final class RangeSelectionInputTests: XCTestCase {
    private func makeHost() throws -> (MainViewModel, NSWindow, NSView, MediaCollectionNSView) {
        preserveUserDefaults(selectionDefaultsKeys, in: self)
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "showMediaAsList")
        defaults.set(false, forKey: "showMediaAsList")
        addTeardownBlock {
            if let original { defaults.set(original, forKey: "showMediaAsList") }
            else { defaults.removeObject(forKey: "showMediaAsList") }
        }
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.thumbnailSize = 100
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RangeInput-\(UUID())")
        model.fileItems = (0..<30).map {
            FileItem(url: directory.appendingPathComponent("photo-\($0).jpg"), isDirectory: false)
        }
        let host = NSHostingView(rootView: GridView(viewModel: model))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        settle(host)
        let collection = try XCTUnwrap(Self.find(MediaCollectionNSView.self, in: host))
        return (model, window, host, collection)
    }

    private func settle(_ host: NSView) {
        waitForLayoutToSettle(host)
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews { if let found = find(type, in: subview) { return found } }
        return nil
    }

    private func selected(_ model: MainViewModel) -> [Int] {
        model.selectedFiles.compactMap { model.fileItems.firstIndex(of: $0) }.sorted()
    }

    private func click(_ index: Int, _ modifiers: NSEvent.ModifierFlags = [], window: NSWindow,
                       collection: NSCollectionView, host: NSView) throws {
        let view = try XCTUnwrap(collection.item(at: IndexPath(item: index, section: 0))).view
        let location = collection.convert(NSPoint(x: view.frame.midX, y: view.frame.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        settle(host)
    }

    /// 矢印キーのイベントを、アプリのキー監視と同じ処理に渡す。
    private func press(_ keyCode: UInt16, _ character: Int, _ modifiers: NSEvent.ModifierFlags = [],
                       window: NSWindow, host: NSView, model: MainViewModel) throws {
        let text = String(Character(UnicodeScalar(character)!))
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union(.function).union(.numericPad),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: keyCode))
        // アプリのキー監視と同じ処理に、実際のキーイベントを渡す。
        XCTAssertTrue(MainWindow.handleArrowKey(event, viewModel: model))
        settle(host)
    }

    func testMouseShiftAndCommandClicks() throws {
        let (model, window, host, collection) = try makeHost()
        try click(2, window: window, collection: collection, host: host)
        try click(8, .shift, window: window, collection: collection, host: host)
        XCTAssertEqual(selected(model), Array(2...8))
        try click(5, .shift, window: window, collection: collection, host: host)
        XCTAssertEqual(selected(model), Array(2...5), "⇧クリックで戻ると縮む")
        try click(3, .command, window: window, collection: collection, host: host)
        XCTAssertEqual(selected(model), [2, 4, 5])
        try click(4, .shift, window: window, collection: collection, host: host)
        XCTAssertEqual(selected(model), [2, 5], "⌘で外した後の⇧クリックは範囲で解除")
        try click(9, [.shift, .command], window: window, collection: collection, host: host)
        XCTAssertEqual(selected(model), [2], "⇧と⌘なら⇧（解除モードの範囲 3〜9）")
        try click(12, window: window, collection: collection, host: host)
        XCTAssertEqual(selected(model), [12])
    }

    func testArrowKeysWithModifiersAndCurrentBorder() throws {
        let (model, window, host, collection) = try makeHost()
        try click(2, window: window, collection: collection, host: host)
        let right: (UInt16, Int) = (124, NSRightArrowFunctionKey)
        let left: (UInt16, Int) = (123, NSLeftArrowFunctionKey)
        try press(right.0, right.1, .shift, window: window, host: host, model: model)
        try press(right.0, right.1, .shift, window: window, host: host, model: model)
        XCTAssertEqual(selected(model), [2, 3, 4], "⇧＋→")
        try press(left.0, left.1, .shift, window: window, host: host, model: model)
        XCTAssertEqual(selected(model), [2, 3], "⇧＋← で縮む")
        try press(right.0, right.1, .command, window: window, host: host, model: model)
        try press(right.0, right.1, .command, window: window, host: host, model: model)
        XCTAssertEqual(selected(model), [2, 3, 4, 5], "⌘＋→ は移動先を足す")
        try press(right.0, right.1, window: window, host: host, model: model)
        XCTAssertEqual(selected(model), [6], "修飾なしの矢印でリセット")

        // カレントのセルだけに枠線の状態が付く。
        let currentCell = try XCTUnwrap(collection.item(at: IndexPath(item: 6, section: 0)) as? MediaGridItem)
        XCTAssertEqual(currentCell.cellView.state?.isCurrent, true)
        let otherCell = try XCTUnwrap(collection.item(at: IndexPath(item: 5, section: 0)) as? MediaGridItem)
        XCTAssertEqual(otherCell.cellView.state?.isCurrent, false)
    }
}

/// 文字入力中や ⌥ 付きの矢印キーは一覧で扱わない。
@MainActor
final class ArrowKeyRoutingTests: XCTestCase {
    func testIgnoresTextEditingAndOptionArrows() throws {
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.fileItems = (0..<5).map { FileItem(url: URL(fileURLWithPath: "/tmp/k\($0).jpg"), isDirectory: false) }
        model.select(model.fileItems[1], modifier: .none)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        window.contentView?.addSubview(field)
        window.makeKeyAndOrderFront(nil)
        func event(_ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 124,
                   character: Int = NSRightArrowFunctionKey) throws -> NSEvent {
            let text = String(Character(UnicodeScalar(character)!))
            return try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags.union(.function),
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: keyCode))
        }
        XCTAssertFalse(MainWindow.handleArrowKey(try event(.option), viewModel: model), "⌥付きは扱わない")
        // 文字を入力中の検索欄では、左右キーは文字の移動に使う。
        field.stringValue = "abc"
        window.makeFirstResponder(field)
        XCTAssertFalse(MainWindow.handleArrowKey(try event([]), viewModel: model), "入力中の左右キー")
        XCTAssertEqual(model.currentFile, model.fileItems[1])
        // 上下キーは入力中でも一覧で扱う。
        XCTAssertTrue(MainWindow.handleArrowKey(
            try event([], keyCode: 125, character: NSDownArrowFunctionKey), viewModel: model))
        // 空の検索欄にフォーカスがあるだけなら、左右キーも一覧で扱う。
        field.stringValue = ""
        window.makeFirstResponder(field)
        model.select(model.fileItems[1], modifier: .none)
        XCTAssertTrue(MainWindow.handleArrowKey(try event([]), viewModel: model))
        XCTAssertEqual(model.currentFile, model.fileItems[2])
    }

    /// フォルダツリー（NSOutlineView）はフォーカスを取らない。ツリーをクリックした後も、矢印キーはグリッドを動かす。
    func testFolderTreeOutlineRefusesFocusSoArrowKeysStillMoveGrid() throws {
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.fileItems = (0..<5).map { FileItem(url: URL(fileURLWithPath: "/tmp/t\($0).jpg"), isDirectory: false) }
        model.select(model.fileItems[1], modifier: .none)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let outline = FolderOutlineView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(outline)
        window.makeKeyAndOrderFront(nil)
        _ = window.makeFirstResponder(outline)
        XCTAssertFalse(window.firstResponder === outline, "ツリーはフォーカスを取らない")
        let text = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: 124))
        XCTAssertTrue(MainWindow.handleArrowKey(event, viewModel: model))
        XCTAssertEqual(model.currentFile, model.fileItems[2])
    }
}
