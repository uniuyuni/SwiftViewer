import Foundation

/// 見えていない項目のサムネイルを、低い優先度で先に作っておく。
///
/// - 見えている項目はセル自身が高い優先度（`.visible`）で読み込む。ここでは低い優先度
///   （`.background`、`ImageWorkLimiter` が同時実行数を制限）と低い QoS で残りを作る。
/// - 作る順番は、見えている範囲に近い項目から（前後交互）。スクロールで範囲が変わったら、
///   次に選ぶ項目から新しい範囲を基準にする。
/// - 作った画像はディスクに置き、メモリキャッシュには入れない。
/// - フォルダ（項目の並び）やサイズが変わったら、残りを取り消して作り直す。
@MainActor
final class ThumbnailPrefetcher {
    typealias Work = (FileItem, CGSize) async -> Bool

    let workerCount: Int
    private let work: Work
    private var items: [FileItem] = []
    private var size: CGSize = .zero
    private var finished: [Bool] = []
    private var visible: Range<Int> = 0..<0
    private var up = 0
    private var down = -1
    private var preferUp = true
    private var workers: [Task<Void, Never>] = []
    private(set) var completedCount = 0
    var onFinished: (() -> Void)?

    init(workerCount: Int = 2, work: Work? = nil) {
        self.workerCount = workerCount
        self.work = work ?? { item, size in
            await ThumbnailGenerator.shared.prefetchThumbnail(
                for: item.url, size: size, orientation: item.orientation, revision: item.modificationDate)
        }
    }

    var totalCount: Int { items.count }
    var isRunning: Bool { !workers.isEmpty }

    func start(items newItems: [FileItem], size newSize: CGSize, visible range: Range<Int>) {
        cancel()
        items = newItems
        size = newSize
        finished = Array(repeating: false, count: newItems.count)
        completedCount = 0
        updateVisible(range)
        guard !newItems.isEmpty else { return }
        workers = (0..<workerCount).map { _ in
            Task(priority: .utility) { @MainActor [weak self] in
                while !Task.isCancelled, let self, let index = self.nextIndex() {
                    let item = self.items[index]
                    let size = self.size
                    _ = await self.work(item, size)
                    guard !Task.isCancelled else { return }
                    self.completedCount += 1
                }
                guard let self, !Task.isCancelled else { return }
                self.workerDidFinish()
            }
        }
    }

    func cancel() {
        workers.forEach { $0.cancel() }
        workers = []
    }

    /// 表示範囲が変わったら、次の項目からその範囲の近くを優先する。
    func updateVisible(_ range: Range<Int>) {
        let clamped = range.clamped(to: 0..<max(0, items.count))
        visible = clamped
        up = clamped.lowerBound
        down = clamped.lowerBound - 1
    }

    /// 表示範囲の先頭から、後ろと前を交互に、まだ作っていない項目を選ぶ。
    private func nextIndex() -> Int? {
        while up < items.count, finished[up] { up += 1 }
        while down >= 0, finished[down] { down -= 1 }
        let canUp = up < items.count
        let canDown = down >= 0
        guard canUp || canDown else { return nil }
        let index: Int
        // 見えている範囲の中は先に、その外は前後交互に進む。
        if canUp && (up < visible.upperBound || !canDown || preferUp) {
            index = up
            up += 1
            if up > visible.upperBound { preferUp = false }
        } else {
            index = down
            down -= 1
            preferUp = true
        }
        finished[index] = true
        return index
    }

    private func workerDidFinish() {
        guard workers.contains(where: { !$0.isCancelled }) else { return }
        if completedCount >= items.count {
            workers = []
            onFinished?()
        }
    }
}
