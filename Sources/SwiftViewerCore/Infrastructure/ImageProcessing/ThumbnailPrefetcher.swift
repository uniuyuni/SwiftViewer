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

    /// 見えている範囲から前後それぞれ何件まで先に作るか。大きなカタログで全件を作り続け、
    /// ディスクキャッシュから見えている項目を追い出さないための上限。
    let window: Int

    init(workerCount: Int = 2, window: Int = 1500, work: Work? = nil) {
        self.workerCount = workerCount
        self.window = window
        self.work = work ?? { item, size in
            await ThumbnailGenerator.shared.prefetchThumbnail(
                for: item.url, size: size, orientation: item.orientation, revision: item.modificationDate)
        }
    }

    var totalCount: Int { items.count }
    var isRunning: Bool { !workers.isEmpty }
    private var activeWorkers = 0
    private var generation = 0

    func start(items newItems: [FileItem], size newSize: CGSize, visible range: Range<Int>) {
        cancel()
        items = newItems
        size = newSize
        finished = Array(repeating: false, count: newItems.count)
        completedCount = 0
        updateVisible(range)
    }

    func cancel() {
        generation += 1
        workers.forEach { $0.cancel() }
        workers = []
        activeWorkers = 0
    }

    /// 表示範囲が変わったら、次の項目からその範囲の近くを優先する。
    /// 窓の端まで作り終えて止まっていたら、新しい範囲で作業を再開する。
    func updateVisible(_ range: Range<Int>) {
        let clamped = range.clamped(to: 0..<max(0, items.count))
        visible = clamped
        up = clamped.lowerBound
        down = clamped.lowerBound - 1
        preferUp = true
        if workers.isEmpty, !items.isEmpty { spawnWorkers() }
    }

    private func spawnWorkers() {
        let current = generation
        activeWorkers = workerCount
        workers = (0..<workerCount).map { _ in
            Task(priority: .utility) { @MainActor [weak self] in
                while !Task.isCancelled, let self, let index = self.nextIndex() {
                    let item = self.items[index]
                    let size = self.size
                    _ = await self.work(item, size)
                    guard !Task.isCancelled, self.generation == current else { return }
                    self.completedCount += 1
                }
                guard let self, !Task.isCancelled, self.generation == current else { return }
                self.workerDidFinish()
            }
        }
    }

    /// 表示範囲の先頭から、後ろと前を交互に、まだ作っていない項目を選ぶ。
    private func nextIndex() -> Int? {
        let upperLimit = min(items.count, visible.upperBound + window)
        let lowerLimit = max(0, visible.lowerBound - window)
        while up < upperLimit, finished[up] { up += 1 }
        while down >= lowerLimit, finished[down] { down -= 1 }
        let canUp = up < upperLimit
        let canDown = down >= lowerLimit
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
        activeWorkers -= 1
        guard activeWorkers == 0 else { return }
        workers = []
        // 全項目を作り終えたときだけ完了を知らせる（窓の端で止まっただけなら、範囲が動けば再開する）。
        if !finished.contains(false) { onFinished?() }
    }
}
