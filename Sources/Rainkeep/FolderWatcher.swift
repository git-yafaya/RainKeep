// 盯着下载目录：里面有文件或文件夹变化就回调（FSEvents 把一秒内的变化合成一次）
import CoreServices
import RainkeepCore
import Foundation

final class FolderWatcher {
    private static let latency: CFTimeInterval = 1
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void

    init(_ folder: URL, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let onChange = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // 下载中的 .part 每秒都在写，只有它们变了不用重扫
            guard changed.contains(where: { Naming.partialBaseName(($0 as NSString).lastPathComponent) == nil }) else { return }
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
