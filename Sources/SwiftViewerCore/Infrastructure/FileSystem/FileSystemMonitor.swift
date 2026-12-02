import Foundation

class FileSystemMonitor {
    static let shared = FileSystemMonitor()
    
    private var monitorSource: DispatchSourceFileSystemObject?
    private var monitoredURL: URL?
    private var fileDescriptor: Int32 = -1
    
    private init() {}
    
    /// 一時停止の回数。重なった一時停止は、すべて再開されるまで止めたままにする。
    private var suspendCount = 0
    private var isSuspended: Bool { suspendCount > 0 }
    private let lock = NSLock()
    
    func suspend() {
        lock.lock()
        suspendCount += 1
        lock.unlock()
    }
    
    func resume() {
        lock.lock()
        suspendCount = max(0, suspendCount - 1)
        lock.unlock()
    }

    /// テスト用：前のテストの書き込みが残した一時停止を取り除く（共有のインスタンスのため）。
    func resetSuspensionForTesting() {
        lock.lock()
        suspendCount = 0
        lock.unlock()
    }
    
    func startMonitoring(url: URL, onChange: @escaping () -> Void) {
        stopMonitoring()
        
        monitoredURL = url
        fileDescriptor = open(url.path, O_EVTONLY)
        
        guard fileDescriptor != -1 else { return }
        
        Logger.shared.log("FileSystemMonitor: Started monitoring \(url.path)")
        
        monitorSource = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fileDescriptor, eventMask: [.write, .delete, .rename, .extend, .attrib], queue: DispatchQueue.global())
        
        monitorSource?.setEventHandler { [weak self] in
            guard let self = self else { return }
            
            self.lock.lock()
            if self.isSuspended {
                self.lock.unlock()
                Logger.shared.log("FileSystemMonitor: Change detected but suspended. Ignoring.")
                return
            }
            self.lock.unlock()
            
            let event = self.monitorSource?.data
            Logger.shared.log("FileSystemMonitor: Change detected in \(url.path). Event: \(event?.rawValue ?? 0)")
            onChange()
        }
        
        let fd = fileDescriptor
        monitorSource?.setCancelHandler {
            close(fd)
        }
        
        monitorSource?.resume()
    }
    
    func stopMonitoring() {
        monitorSource?.cancel()
        monitorSource = nil
        // Closing is handled in cancel handler
    }
}
