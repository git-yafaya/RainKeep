// 盯着下载目录：里面有文件或文件夹变化就回调（FSEvents 把一秒内的变化合成一次）
import CoreServices
import RainkeepCore
import Foundation

final class FolderWatcher {
    private static let latency: CFTimeInterval = 1
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void
    private let filter: ScanFilter

    struct ScanFilter {
        private let stagingPaths: [String]

        init(_ folder: URL) {
            // FSEvents 可能返回 /private/var 等真实路径。只在开始监听时解析，避免逐个事件访问磁盘。
            var roots: Set<String> = [folder.path, folder.resolvingSymlinksInPath().path]
            if let resolved = realpath(folder.path, nil) {
                roots.insert(String(cString: resolved))
                free(resolved)
            }
            stagingPaths = roots.map { ($0 as NSString).appendingPathComponent(".rainkeep-bt") }
        }

        func needsScan(_ paths: [String], flags: FSEventStreamEventFlags = 0) -> Bool {
            let rescan = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            if flags & FSEventStreamEventFlags(rescan) != 0 { return true }
            return paths.contains { path in
                if stagingPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return false }
                return Naming.partialBaseName((path as NSString).lastPathComponent) == nil
            }
        }
    }

    init(_ folder: URL, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        filter = ScanFilter(folder)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let combined = UnsafeBufferPointer(start: flags, count: count).reduce(0, |)
            guard watcher.filter.needsScan(changed, flags: combined) else { return }
            let onChange = watcher.onChange
            MainActor.assumeIsolated { onChange() }
        }
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               Self.latency, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
