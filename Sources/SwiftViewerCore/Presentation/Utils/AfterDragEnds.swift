import AppKit

/// ドラッグが終わってから処理を行う。ドロップで出す確認のダイアログに使う。
///
/// ドロップの処理中は、AppKit がドラッグ用の入れ子のランループを回している。`DispatchQueue.main.async` の
/// ブロックもその中で動くため、そのままではダイアログがドラッグの途中で始まってしまう（2.116 の調査用の記録で確認）。
/// ドラッグの間は NSApplication のイベントキューが読まれないので、キューの末尾に印のイベントを置き、
/// それが通常のイベントループで読まれたときに実行する。
@MainActor
enum AfterDragEnds {
    private static var pending: [() -> Void] = []
    private static var monitor: Any?
    private static let marker = 0x5357_4447  // 印（"SWDG"）

    static func run(_ action: @escaping () -> Void) {
        pending.append(action)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            guard event.data1 == marker else { return event }
            MainActor.assumeIsolated { flush() }
            return nil
        }
        let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: 0, data1: marker, data2: 0)
        if let event { NSApp.postEvent(event, atStart: false) } else { flush() }
    }

    private static func flush() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let actions = pending
        pending = []
        actions.forEach { $0() }
    }
}
