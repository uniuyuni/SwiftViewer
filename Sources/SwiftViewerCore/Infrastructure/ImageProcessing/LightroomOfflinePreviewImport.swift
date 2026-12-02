import AppKit
import Foundation

enum LightroomOfflinePreviewImport {
    struct Item: Sendable {
        let uuid: UUID
        let url: URL
        let imageID: Int?
        let orientation: Int?
    }

    struct Report: Sendable {
        var saved = 0
        var existing = 0
        var missing = 0
        var failed = 0
        var firstError: String?
    }

    private enum Outcome {
        case saved, existing, missing, cancelled
        case failed(String)
    }

    static func run(
        items: [Item], catalogURL: URL, destination: URL?, progress: (@Sendable (Double) -> Void)?
    ) async -> Report {
        guard !items.isEmpty else { return Report() }
        guard let destination, let store = OfflinePreviewStore(catalogDirectory: destination, createIfNeeded: true) else {
            return Report(failed: items.count, firstError: "オフライン画像の保存先を開けませんでした。")
        }
        let reader = LightroomPreviewReader(catalogURL: catalogURL)
        return await withTaskGroup(of: Outcome.self) { group in
            var remaining = items.makeIterator()
            func submit(_ item: Item) {
                group.addTask(priority: .utility) {
                    guard !Task.isCancelled else { return .cancelled }
                    if store.contains(item.uuid) { return .existing }
                    guard let image = autoreleasepool(invoking: { makeImage(item, reader: reader) }) else {
                        return Task.isCancelled ? .cancelled : .missing
                    }
                    do {
                        try Task.checkCancellation()
                        try autoreleasepool { try store.save(image, for: item.uuid) }
                        return .saved
                    } catch is CancellationError {
                        return .cancelled
                    } catch {
                        return .failed(error.localizedDescription)
                    }
                }
            }
            for _ in 0..<min(3, items.count) {
                if let item = remaining.next() { submit(item) }
            }
            var report = Report()
            var processed = 0
            while let outcome = await group.next() {
                switch outcome {
                case .saved: report.saved += 1
                case .existing: report.existing += 1
                case .missing: report.missing += 1
                case .failed(let message):
                    report.failed += 1
                    if report.firstError == nil { report.firstError = message }
                case .cancelled: break
                }
                processed += 1
                if processed.isMultiple(of: 32) || processed == items.count {
                    progress?(Double(processed) / Double(items.count))
                }
                if !Task.isCancelled, let item = remaining.next() { submit(item) }
            }
            return report
        }
    }

    static func makeImage(_ item: Item, reader: LightroomPreviewReader?) -> CGImage? {
        OfflinePreviewImage.make(from: item.url, orientation: item.orientation, maxEdge: OfflinePreviewHEICEncoder.defaultMaxEdge) {
            guard let id = item.imageID, let preview = reader?.preview(for: id) else { return nil }
            return OfflinePreviewImage.Alternative(
                source: preview.source, longEdge: preview.longEdge,
                orientation: preview.orientation, colorSpace: preview.colorSpace)
        }
    }
}
