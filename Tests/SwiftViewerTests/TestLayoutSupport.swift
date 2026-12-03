import AppKit

/// レイアウトと非同期の更新が落ち着くまで待つ。固定の回数・時間だけ回すと、負荷が高いときに
/// レイアウトの途中で検証してしまうので、ビューの位置が数回続けて変わらなくなるまで待つ。
@MainActor
func waitForLayoutToSettle(_ host: NSView, minimum: TimeInterval = 0.12, timeout: TimeInterval = 3) {
    func signature(_ view: NSView) -> Int {
        var hasher = Hasher()
        func visit(_ view: NSView) {
            hasher.combine(view.frame.origin.x)
            hasher.combine(view.frame.origin.y)
            hasher.combine(view.frame.width)
            hasher.combine(view.frame.height)
            hasher.combine(view.bounds.origin.y)
            view.subviews.forEach(visit)
        }
        visit(view)
        return hasher.finalize()
    }
    let start = Date()
    var last = signature(host)
    var stableRounds = 0
    while Date().timeIntervalSince(start) < timeout {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let current = signature(host)
        stableRounds = current == last ? stableRounds + 1 : 0
        last = current
        if stableRounds >= 3, Date().timeIntervalSince(start) >= minimum { return }
    }
}

import XCTest

/// テストが書き換える設定を、終わったら元に戻す（後に動くテストの初期状態を変えないため）。
func preserveUserDefaults(_ keys: [String], in testCase: XCTestCase) {
    let defaults = UserDefaults.standard
    let originals = keys.map { ($0, defaults.object(forKey: $0)) }
    testCase.addTeardownBlock {
        for (key, value) in originals {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
}

/// 一覧・選択のテストが触る設定（カレントの記録と分割の幅）。
let selectionDefaultsKeys = ["lastSelectedFile", "NSSplitView Subview Frames SidebarSplitView", "SidebarSplitView.sidebarWidth", "columnVisibility"]
