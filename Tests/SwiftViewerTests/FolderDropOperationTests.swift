import XCTest
@testable import SwiftViewerCore

/// フォルダへのドロップの判定（コピー／移動／禁止）。ファイルは作らない純関数のテスト。
final class FolderDropOperationTests: XCTestCase {
    private let target = URL(fileURLWithPath: "/Photos/Target")
    private let file = URL(fileURLWithPath: "/Photos/Inbox/a.jpg")

    private func resolve(
        _ sources: [URL], target: URL? = nil, sameVolume: Bool?, option: Bool = false, command: Bool = false
    ) -> FolderDropOperation {
        FolderDropOperation.resolve(
            sources: sources, target: target ?? self.target, sameVolume: sameVolume, option: option, command: command)
    }

    func testVolumeAndModifierTable() {
        // 同じボリューム：移動。⌥でコピー、⌘は移動のまま。
        XCTAssertEqual(resolve([file], sameVolume: true), .move)
        XCTAssertEqual(resolve([file], sameVolume: true, option: true), .copy)
        XCTAssertEqual(resolve([file], sameVolume: true, command: true), .move)
        // 別のボリューム：コピー。⌘で移動、⌥はコピーのまま。
        XCTAssertEqual(resolve([file], sameVolume: false), .copy)
        XCTAssertEqual(resolve([file], sameVolume: false, command: true), .move)
        XCTAssertEqual(resolve([file], sameVolume: false, option: true), .copy)
        // ボリュームが分からない外部のドラッグ：コピー。⌘で移動。
        XCTAssertEqual(resolve([], sameVolume: nil), .copy)
        XCTAssertEqual(resolve([], sameVolume: nil, command: true), .move)
        XCTAssertEqual(resolve([], sameVolume: nil, option: true), .copy)
    }

    func testSelfDescendantAndParentAreForbidden() {
        let folder = URL(fileURLWithPath: "/Photos/Target")
        XCTAssertEqual(resolve([folder], sameVolume: true), .forbidden, "自分自身")
        XCTAssertEqual(resolve([URL(fileURLWithPath: "/Photos")], sameVolume: true), .forbidden, "ドロップ先が自分の下位")
        XCTAssertEqual(resolve([URL(fileURLWithPath: "/Photos/Target/a.jpg")], sameVolume: true), .forbidden, "今いる親フォルダ")
        // 修飾キーでも変わらない。
        XCTAssertEqual(resolve([folder], sameVolume: false, option: true, command: true), .forbidden)
        // 前方一致だけの別フォルダ（/Photos/Target2 は /Photos/Target の下位ではない）。
        XCTAssertEqual(resolve([URL(fileURLWithPath: "/Photos/Targ")], sameVolume: true), .move)
        // 複数のうち一つでも禁止なら全体が禁止。
        XCTAssertEqual(resolve([file, folder], sameVolume: true), .forbidden)
    }

    func testInternalSourcesUseSelectionOnlyWhenDraggedItemIsSelected() {
        let other = URL(fileURLWithPath: "/Photos/Inbox/b.jpg")
        XCTAssertEqual(FolderDropOperation.internalSources(dragged: file, selected: [file, other]), [file, other])
        XCTAssertEqual(FolderDropOperation.internalSources(dragged: file, selected: [other]), [file])
    }

    func testSameVolumeReadsRealVolumeAndUnknownForMissingPaths() throws {
        let tmp = FileManager.default.temporaryDirectory
        XCTAssertEqual(FolderDropOperation.sameVolume(sources: [tmp], target: tmp), true)
        XCTAssertNil(FolderDropOperation.sameVolume(sources: [URL(fileURLWithPath: "/no/such/\(UUID())")], target: tmp))
        XCTAssertNil(FolderDropOperation.sameVolume(sources: [], target: tmp))
    }
}
