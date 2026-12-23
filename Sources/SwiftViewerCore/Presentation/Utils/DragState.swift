import AppKit

class DragState {
    static let shared = DragState()
    
    var currentDragSource: URL?
    var dragStartTime: Date?
    
    // Timeout for drag state validity (e.g., 60 seconds)
    private let timeout: TimeInterval = 60
    
    var isValid: Bool {
        guard let start = dragStartTime else { return false }
        return Date().timeIntervalSince(start) < timeout
    }
    
    private init() {}
    
    func startDrag(url: URL) {
        currentDragSource = url
        dragStartTime = Date()
    }
    
    /// 今のドラッグがアプリ内のものなら、そのドラッグ元。SwiftUI の `.onDrag` には終了の通知が無く
    /// 前のドラッグの情報が残るので、ドラッグ中のペーストボードに同じ URL があるときだけ内部とみなす
    /// （Finder からのドロップを、前に掴んだ写真の移動にしない）。
    func source(in pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> URL? {
        guard isValid, let currentDragSource else { return nil }
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let path = currentDragSource.standardizedFileURL.path
        return urls.contains { $0.standardizedFileURL.path == path } ? currentDragSource : nil
    }

    func clear() {
        currentDragSource = nil
        dragStartTime = nil
    }
}
