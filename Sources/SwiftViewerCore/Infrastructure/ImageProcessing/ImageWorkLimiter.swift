import Foundation

actor ImageWorkLimiter {
    enum Priority: Int, CaseIterable, Sendable {
        case background, visible, selected
    }

    private let capacity: Int
    private var active = 0
    private var backgroundActive = 0
    private var waiting: [Priority: [UUID]] = [:]
    private var continuations: [UUID: CheckedContinuation<Bool, Never>] = [:]

    init(capacity: Int = 5) {
        precondition(capacity >= 2)
        self.capacity = capacity
    }

    var waitingCount: Int { continuations.count }

    func acquire(_ priority: Priority) async -> Bool {
        guard !Task.isCancelled else { return false }
        if canStart(priority), !hasWaiting(above: priority) {
            start(priority)
            return true
        }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    continuations[id] = continuation
                    waiting[priority, default: []].append(id)
                }
            }
        } onCancel: {
            Task { await self.cancel(id, priority: priority) }
        }
    }

    func release(_ priority: Priority) {
        active -= 1
        if priority == .background { backgroundActive -= 1 }
        admitWaiting()
    }

    private func canStart(_ priority: Priority) -> Bool {
        // バックグラウンド（見えていない項目の先行作成など）は表示用とは別枠で数え、
        // 表示用の枠を減らさない。表示用の枠が埋まっている間は新しく始めない。
        let foreground = active - backgroundActive
        switch priority {
        case .selected:
            // 一覧のデコードが詰まっていても、選択画像用の枠を残す。
            return foreground < capacity
        case .visible:
            return foreground < capacity - 1
        case .background:
            return backgroundActive < max(1, capacity - 2) && foreground < capacity - 1
        }
    }

    private func hasWaiting(above priority: Priority) -> Bool {
        Priority.allCases.contains { $0.rawValue > priority.rawValue && !(waiting[$0]?.isEmpty ?? true) }
    }

    private func start(_ priority: Priority) {
        active += 1
        if priority == .background { backgroundActive += 1 }
    }

    private func cancel(_ id: UUID, priority: Priority) {
        guard let continuation = continuations.removeValue(forKey: id) else { return }
        waiting[priority]?.removeAll { $0 == id }
        continuation.resume(returning: false)
        admitWaiting()
    }

    private func admitWaiting() {
        for priority in Priority.allCases.reversed() {
            while canStart(priority), let id = waiting[priority]?.first {
                waiting[priority]?.removeFirst()
                guard let continuation = continuations.removeValue(forKey: id) else { continue }
                start(priority)
                continuation.resume(returning: true)
            }
        }
    }
}
