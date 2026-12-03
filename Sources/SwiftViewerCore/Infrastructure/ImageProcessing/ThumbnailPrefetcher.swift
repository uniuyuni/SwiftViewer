import Foundation

/// 見えていない項目のサムネイルを、低い優先度で先に作っておく。
///
/// - 見えている項目はセル自身が高い優先度（`.visible`）で読み込むので、ここでは作らない
///   （同じ画像を二重に展開して、見えている所の表示を遅らせないため）。見えていない残りを
///   低い優先度（`.background`、`ImageWorkLimiter` が同時実行数を制限）と低い QoS で作る。
/// - 作る順番は、見えている範囲のすぐ外から（下を先に、その後は前後交互）。スクロールで範囲が
///   変わったら、次に選ぶ項目から新しい範囲を基準にする。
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
    /// ディスクキャッシュ（2GB、1件 10KB 前後）から見えている項目を追い出さないための上限。
    /// 2.97 で 1,500 件にしたところ、それより先が裏で作られなくなったため、通常のフォルダは全件に届く値にした。
    let window: Int

    init(workerCount: Int = 2, window: Int = 50_000, work: Work? = nil) {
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
        // 見えている項目はセルが読み込むので、その外側から始める。
        up = clamped.upperBound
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

    /// 表示範囲のすぐ外から、後ろと前を交互に、まだ作っていない項目を選ぶ。
    private func nextIndex() -> Int? {
        let upperLimit = min(items.count, visible.upperBound + window)
        let lowerLimit = max(0, visible.lowerBound - window)
        while up < upperLimit, finished[up] { up += 1 }
        while down >= lowerLimit, finished[down] { down -= 1 }
        let canUp = up < upperLimit
        let canDown = down >= lowerLimit
        guard canUp || canDown else { return nil }
        let index: Int
        // 前後交互に進む（最初は下）。
        if canUp && (!canDown || preferUp) {
            index = up
            up += 1
            preferUp = false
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
        // 見えている項目（セルが作る）以外を作り終えたときだけ完了を知らせる
        // （窓の端で止まっただけなら、範囲が動けば再開する）。
        if !finished.indices.contains(where: { !finished[$0] && !visible.contains($0) }) { onFinished?() }
    }
}
