import CoreServices
import Foundation

class FileSystemMonitor {
    /// テスト用の共有インスタンス。画面は、ウインドウごと（`MainViewModel` ごと）に自分のものを持つ。
    static let shared = FileSystemMonitor()

    private var monitorSource: DispatchSourceFileSystemObject?
    private var stream: FSEventStreamRef?
    private var onChange: (() -> Void)?

    init() {}

    deinit {
        stopMonitoring()
    }

    /// 一時停止の回数。重なった一時停止は、すべて再開されるまで止めたままにする。
    private var suspendCount = 0
    /// 一時停止中に変更があった。最後の再開で一度だけ知らせる（捨てると一覧が古いままになる）。
    private var missedChange = false
    private let lock = NSLock()

    func suspend() {
        lock.lock()
        suspendCount += 1
        lock.unlock()
    }

    func resume() {
        lock.lock()
        suspendCount = max(0, suspendCount - 1)
        let notify = suspendCount == 0 && missedChange ? onChange : nil
        if suspendCount == 0 { missedChange = false }
        lock.unlock()
        notify?()
    }

    /// テスト用：前のテストの書き込みが残した一時停止を取り除く（共有のインスタンスのため）。
    func resetSuspensionForTesting() {
        lock.lock()
        suspendCount = 0
        missedChange = false
        lock.unlock()
    }

    /// `url` の変更を監視する。`recursive` なら下位フォルダの中も監視する（FSEvents）。
    func startMonitoring(url: URL, recursive: Bool = false, onChange: @escaping () -> Void) {
        stopMonitoring()
        lock.withLock { self.onChange = onChange }
        if recursive {
            startStream(url: url)
        } else {
            startSource(url: url)
        }
    }

    private func startSource(url: URL) {
        let fileDescriptor = open(url.path, O_EVTONLY)
        guard fileDescriptor != -1 else { return }
        Logger.shared.log("FileSystemMonitor: Started monitoring \(url.path)")

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor, eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: DispatchQueue.global())
        // `monitorSource` は停止（メインスレッド）で書き換わるので、ハンドラはこの source を直接読む。
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            Logger.shared.log("FileSystemMonitor: Change detected in \(url.path). Event: \(source.data.rawValue)")
            self.changeDetected()
        }
        source.setCancelHandler { close(fileDescriptor) }
        monitorSource = source
        source.resume()
    }

    private final class StreamContext {
        weak var monitor: FileSystemMonitor?
        let root: String
        init(monitor: FileSystemMonitor, root: String) {
            self.monitor = monitor
            self.root = root
        }
    }

    private func startStream(url: URL) {
        // FSEvents はシンボリックリンクを解決したパス（/private/var など）で知らせる。
        let root = realpath(url.path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? url.path
        let info = Unmanaged.passRetained(StreamContext(monitor: self, root: root))
        var context = FSEventStreamContext(
            version: 0, info: info.toOpaque(), retain: nil,
            release: { pointer in
                if let pointer { Unmanaged<StreamContext>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let context = Unmanaged<StreamContext>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let relevant = zip(paths, UnsafeBufferPointer(start: flags, count: count)).contains {
                FileSystemMonitor.affectsListing(path: $0, flags: $1, root: context.root)
            }
            if relevant { context.monitor?.changeDetected() }
        }
        let options = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3, FSEventStreamCreateFlags(options))
        else {
            info.release()
            return
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "SwiftViewer.FileSystemMonitor"))
        FSEventStreamStart(stream)
        self.stream = stream
        Logger.shared.log("FileSystemMonitor: Started monitoring \(url.path) (subfolders)")
    }

    /// 一覧に影響する変更か。隠しファイルや写真・動画でないファイル（ログなど）の変化では読み直さない。
    static func affectsListing(path: String, flags: FSEventStreamEventFlags, root: String) -> Bool {
        let rescan = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
        if flags & FSEventStreamEventFlags(rescan) != 0 { return true }
        let relative = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
        if relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return false }
        if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 { return true }
        return FileConstants.allAllowedExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    private func changeDetected() {
        lock.lock()
        if suspendCount > 0 {
            missedChange = true
            lock.unlock()
            Logger.shared.log("FileSystemMonitor: Change detected but suspended. Will notify on resume.")
            return
        }
        let handler = onChange
        lock.unlock()
        handler?()
    }

    func stopMonitoring() {
        lock.withLock {
            onChange = nil
            missedChange = false
        }
        // Closing is handled in cancel handler
        monitorSource?.cancel()
        monitorSource = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }
}
