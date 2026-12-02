import AppKit
import Combine
import CoreData
import Foundation

@MainActor
public class ThumbnailGenerationService: ObservableObject {
    public static let shared = ThumbnailGenerationService()

    @Published public var isGenerating = false
    @Published public var progress: Double = 0
    @Published public var remainingCount: Int = 0
    @Published public var statusMessage = ""
    @Published private(set) var incompleteCount = 0
    @Published private(set) var unavailablePreviewCount = 0

    private var queue: ArraySlice<NSManagedObjectID> = []
    private var pending = Set<NSManagedObjectID>()
    private var currentTask: Task<Void, Never>?
    private var generation = UUID()
    private let persistence: PersistenceController
    private let cache: ThumbnailCacheService
    private var total = 0
    private var failed = 0
    private var forceRegeneration = Set<NSManagedObjectID>()
    private var suspendCount = 0
    private var isSuspended: Bool { suspendCount > 0 }
    private var lastUpdate = ContinuousClock.now

    init(persistence: PersistenceController = .shared, cache: ThumbnailCacheService = .shared) {
        self.persistence = persistence
        self.cache = cache
    }

    public func enqueue(items: [NSManagedObjectID], regenerate: Bool = false) {
        if regenerate { forceRegeneration.formUnion(items) }
        let added = items.filter { pending.insert($0).inserted }
        guard !added.isEmpty else { return }
        if !isGenerating {
            total = 0
            failed = 0
            incompleteCount = 0
        }
        total += added.count
        queue.append(contentsOf: added)
        isGenerating = true
        statusMessage = "Generating thumbnails..."
        publishProgress()
        processQueue()
    }

    func updateUnavailablePreviewCount(_ count: Int) {
        unavailablePreviewCount = count
    }

    public func cancelAll() {
        currentTask?.cancel()
        currentTask = nil
        generation = UUID()
        queue = []
        pending.removeAll()
        total = 0
        failed = 0
        incompleteCount = 0
        unavailablePreviewCount = 0
        forceRegeneration.removeAll()
        remainingCount = 0
        progress = 0
        isGenerating = false
        statusMessage = "Cancelled"
    }

    public func cancelGeneration(for items: [NSManagedObjectID]) {
        let removed = Set(items)
        guard !pending.isDisjoint(with: removed) else { return }
        pending.subtract(removed)
        forceRegeneration.subtract(removed)
        queue.removeAll { removed.contains($0) }
        if pending.isEmpty {
            cancelAll()
        } else {
            publishProgress()
        }
    }

    /// 一時停止は回数で数え、重なった一時停止がすべて再開されるまで止めたままにする。
    public func suspend() {
        suspendCount += 1
    }

    public func resume() {
        suspendCount = max(0, suspendCount - 1)
        if suspendCount == 0 { processQueue() }
    }

    private func publishProgress() {
        remainingCount = pending.count
        incompleteCount = failed
        progress = total > 0 ? Double(total - pending.count) / Double(total) : 0
        lastUpdate = .now
    }

    private func nextBatch(generation token: UUID) -> [NSManagedObjectID] {
        guard generation == token, !isSuspended else { return [] }
        let batch = Array(queue.prefix(10))
        queue.removeFirst(batch.count)
        if queue.isEmpty { queue = [] }
        return batch
    }

    private func isPending(_ id: NSManagedObjectID, generation token: UUID) -> Bool {
        generation == token && pending.contains(id)
    }

    private func finish(_ batch: [NSManagedObjectID], failed incompleteIDs: [NSManagedObjectID], generation token: UUID) {
        guard generation == token else { return }
        failed += incompleteIDs.filter { pending.contains($0) }.count
        pending.subtract(batch)
        forceRegeneration.subtract(batch)
        if pending.isEmpty || lastUpdate.duration(to: .now) >= .milliseconds(500) {
            publishProgress()
        }
    }

    private func processQueue() {
        guard currentTask == nil, !isSuspended, !queue.isEmpty else { return }
        let token = generation
        let context = persistence.newBackgroundContext()
        let cache = self.cache
        let directory = cache.directory
        let configuredSide = UserDefaults.standard.integer(forKey: "previewImageSize")
        let side = configuredSide > 0 ? min(configuredSide, 3840) : OfflinePreviewHEICEncoder.defaultMaxEdge
        let workers = side >= 3840 ? 1 : (side >= 2048 ? 2 : 3)

        currentTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let batch = await self.nextBatch(generation: token)
                guard !batch.isEmpty else { break }
                let forced = await self.forceRegeneration.intersection(batch)
                let items = await context.perform {
                    batch.compactMap { id -> WorkItem? in
                        guard let item = try? context.existingObject(with: id) as? MediaItem,
                              let path = item.originalPath, let uuid = item.id else { return nil }
                        return WorkItem(objectID: id, url: URL(fileURLWithPath: path), uuid: uuid,
                                        orientation: Int(item.orientation), hasMetadata: item.exifData != nil)
                    }
                }

                let offlinePreviews = items.isEmpty ? nil : cache.offlinePreviews(in: directory, createIfNeeded: true)
                if !items.isEmpty, offlinePreviews == nil {
                    Logger.shared.log("オフラインプレビューの保存先を開けません: \(directory.path)")
                }
                let incomplete = await withTaskGroup(of: NSManagedObjectID?.self) { group in
                    var remaining = items.makeIterator()
                    func submit(_ item: WorkItem) {
                        group.addTask {
                            guard await self.isPending(item.objectID, generation: token) else { return nil }
                            guard let offlinePreviews else { return item.objectID }
                            let hasPreview = offlinePreviews.contains(item.uuid)
                            if hasPreview, !forced.contains(item.objectID) { return nil }
                            guard FileManager.default.isReadableFile(atPath: item.url.path) else {
                                return hasPreview ? nil : item.objectID
                            }
                            let image = await ThumbnailGenerator.shared.generateOfflinePreview(
                                for: item.url, orientation: item.orientation, maxEdge: side)
                            guard !Task.isCancelled,
                                  await self.isPending(item.objectID, generation: token) else { return nil }
                            guard let image else { return item.objectID }
                            do {
                                try autoreleasepool { try offlinePreviews.save(image, for: item.uuid, maxEdge: side) }
                            } catch is CancellationError {
                                return nil
                            } catch {
                                // 件数だけでは原因が分からないので、理由を記録する。
                                Logger.shared.log("オフラインプレビューを保存できませんでした（\(item.url.lastPathComponent)）: \(error.localizedDescription)")
                                return item.objectID
                            }

                            if !item.hasMetadata,
                               await self.isPending(item.objectID, generation: token),
                               let metadata = await ExifReader.shared.readExif(from: item.url) {
                                await context.perform {
                                    guard let media = try? context.existingObject(with: item.objectID) as? MediaItem,
                                          media.exifData == nil, !media.isDeleted else { return }
                                    MediaRepository.applyExifMetadata(metadata, to: media, in: context)
                                    do {
                                        try context.save()
                                    } catch {
                                        context.rollback()
                                        Logger.shared.log("サムネイルのメタデータを保存できませんでした: \(error)")
                                    }
                                }
                            }
                            return nil
                        }
                    }
                    for _ in 0..<workers {
                        if let item = remaining.next() { submit(item) }
                    }
                    var incomplete: [NSManagedObjectID] = []
                    while let result = await group.next() {
                        if let result { incomplete.append(result) }
                        if !Task.isCancelled, let item = remaining.next() { submit(item) }
                    }
                    return incomplete
                }
                await self.finish(batch, failed: incomplete, generation: token)
            }

            await MainActor.run {
                guard self.generation == token else { return }
                self.currentTask = nil
                if self.pending.isEmpty {
                    self.isGenerating = false
                    self.statusMessage = self.failed == 0 ? "Finished" : "未作成のプレビュー \(self.failed) 件"
                } else {
                    self.processQueue()
                }
            }
        }
    }

    private struct WorkItem {
        let objectID: NSManagedObjectID
        let url: URL
        let uuid: UUID
        let orientation: Int
        let hasMetadata: Bool
    }
}
