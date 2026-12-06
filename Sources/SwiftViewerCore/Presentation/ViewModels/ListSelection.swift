import AppKit

/// 選択操作の修飾。⇧と⌘が同時なら⇧を優先する。
enum ListSelectionModifier {
    case none, extend, toggle

    init(_ flags: NSEvent.ModifierFlags) {
        if flags.contains(.shift) { self = .extend }
        else if flags.contains(.command) { self = .toggle }
        else { self = .none }
    }
}

/// 範囲選択（⇧）のモード。起点を選んだ（⌘で足した）なら追加、外したなら解除。
enum ListSelectionMode { case add, remove }

/// 一覧の選択の規則（クリック・矢印キー共通）。本体の一覧と詳細コピーの一覧で同じ規則を使う。
/// - 修飾なし：その1つだけを選び、起点もそこにする。
/// - ⌘：今の選択を確定し、対象を足す（選択済みなら外す）。起点は対象、モードは足した／外したで決まる。
/// - ⇧：起点から対象までの範囲を、確定済みの選択に足す（解除モードなら外す）。範囲は毎回置き換えるので、
///   戻れば縮む。確定済みの選択と起点は変えない。
struct ListSelection<Item: Hashable> {
    var selected: Set<Item> = []
    /// 確定済みの選択（⇧の範囲を除いた部分）。
    var base: Set<Item> = []
    /// 範囲選択の起点。
    var anchor: Item?
    var mode: ListSelectionMode = .add

    mutating func select(_ item: Item, modifier: ListSelectionModifier, in items: [Item], current: Item?) {
        switch modifier {
        case .none:
            base = [item]
            anchor = item
            mode = .add
            selected = [item]
        case .toggle:
            var newBase = selected
            if newBase.contains(item) {
                newBase.remove(item)
                mode = .remove
            } else {
                newBase.insert(item)
                mode = .add
            }
            base = newBase
            anchor = item
            selected = newBase
        case .extend:
            let start = anchor.flatMap { items.contains($0) ? $0 : nil } ?? current ?? item
            if anchor != start {
                anchor = start
                base = selected
                mode = .add
            }
            guard let from = items.firstIndex(of: start), let to = items.firstIndex(of: item) else {
                selected = base.union([item])
                return
            }
            let range = Set(items[min(from, to)...max(from, to)])
            selected = mode == .add ? base.union(range) : base.subtracting(range)
        }
    }

    /// 選択は変えずに、範囲選択の起点だけを動かす（今の選択を確定済みにし、モードは保つ）。
    mutating func moveAnchor(to item: Item) {
        base = selected
        anchor = item
    }

    /// 選択操作以外で選択が変わったとき（全選択・読み込み直しなど）、それを確定済みの選択とし、
    /// 範囲選択の起点をカレントに合わせる。
    mutating func reset(to selection: Set<Item>, anchor newAnchor: Item?) {
        selected = selection
        base = selection
        anchor = newAnchor
        mode = .add
    }
}
