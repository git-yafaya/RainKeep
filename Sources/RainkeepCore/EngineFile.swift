// 按偏移写入临时文件，保存续传状态并交付最终文件。
import Foundation

/// 清单丢失时，用写入时打开的文件来辨认断点，避免清掉后来放在同一路径的文件。
public struct PartialFileID: Codable, Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }

    public init?(at url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        self.init(info)
    }
}

struct EngineSegment: Codable {
    let start: Int64
    var next: Int64
    var end: Int64?  // 右开边界，单连接下载没有分段边界

    static let full = Self(start: 0, next: 0, end: nil)
    private static let minimumSegmentSize: Int64 = 1 << 20
    static let minimumSplitSize = 2 * minimumSegmentSize

    var remaining: Int64 { (end ?? next) - next }

    static func split(total: Int64?, requested: Int, ranged: Bool) -> [Self] {
        guard ranged, let total, total > 0 else { return [.full] }
        let wanted = requested == 0 ? (total < 4 * minimumSegmentSize ? 1 : 4) : requested
        let count = max(1, min(Int64(wanted), 16, total / minimumSegmentSize))
        let size = total / count
        return (0..<count).map { index in
            let start = index * size
            return Self(start: start, next: start, end: index == count - 1 ? total : start + size)
        }
    }
}

private struct EngineState: Codable {
    let resource: EngineResource
    var segments: [EngineSegment]

    static func load(from manifest: URL) -> Self? {
        guard (try? manifest.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let data = try? Data(contentsOf: manifest) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func canResume(_ current: EngineResource, fileSize: Int64) -> Bool {
        // 同一链接可能换成了同样大小的文件；没有可用于 If-Range 的版本信息就不能接着旧断点写。
        guard current.ifRange != nil, resource == current, let total = current.total, fileSize <= total,
              !segments.isEmpty else { return false }
        var boundary: Int64 = 0
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            guard segment.start == boundary, let end = segment.end, end > boundary, end <= total,
                  (boundary...end).contains(segment.next),
                  segment.next == boundary || segment.next <= fileSize else { return false }
            boundary = end
        }
        return boundary == total
    }
}

public extension DownloadEngine {
    /// 只确认续传清单属于该链接，能否续传还要等服务器返回版本信息。
    static func hasCheckpoint(for url: URL, at destination: URL) -> Bool {
        let manifest = destination.appendingPathExtension("part").appendingPathExtension("json")
        return EngineState.load(from: manifest)?.resource.url == url
    }

    /// 调用方已确认路径没有其他任务占用。这里只清理可确认归属、但清单不可用的断点。
    static func discardBrokenCheckpoint(for item: DownloadItem) throws -> Bool {
        guard let destination = item.destination, let source = item.url else { return false }
        let part = destination.appendingPathExtension("part")
        let manifest = part.appendingPathExtension("json")
        var info = stat()
        guard lstat(part.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        let id = PartialFileID(info)
        if let recorded = item.partialFileID {
            guard recorded == id else { return false }
        } else {
            // 旧存档仅预留路径不能证明写过文件，至少要有与文件长度相符的下载进度。
            guard item.received > 0, info.st_size == item.received else { return false }
        }
        if lstat(manifest.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { return false }
            let data = try Data(contentsOf: manifest)
            if let saved = try? JSONDecoder().decode(EngineState.self, from: data) {
                guard saved.resource.url != source, item.partialFileID != nil else { return false }
            }
            guard PartialFileID(at: part) == id else { return false }
            guard unlink(manifest.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else if errno != ENOENT { return false }
        guard PartialFileID(at: part) == id else { return false }
        guard unlink(part.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return true
    }
}

// 同一把锁保护共享文件偏移、续传记录和进度回调的顺序。
final class EngineFile: @unchecked Sendable {
    private let part: URL
    private let manifest: URL
    private let handle: FileHandle
    let partialFileID: PartialFileID
    private let lock = NSLock()
    private let progress: @Sendable (DownloadProgress) -> Void
    private var state: EngineState
    private var lastProgress: ContinuousClock.Instant?
    private var lastSave = ContinuousClock.now

    let rangeConcurrency: Int
    private var nextUnclaimedIndex = 0

    init(_ job: DownloadJob, resource: EngineResource, ranged: Bool,
         progress: @escaping @Sendable (DownloadProgress) -> Void) throws {
        part = job.destination.appendingPathExtension("part")
        manifest = part.appendingPathExtension("json")
        self.progress = progress
        let plan = EngineSegment.split(total: resource.total, requested: job.segments, ranged: ranged)
        rangeConcurrency = plan.first?.end == nil ? 0 : plan.count
        state = EngineState(resource: resource, segments: plan)

        // 分配任务名和真正落盘之间，其他程序也可能创建同名文件。
        let exists = FileManager.default.fileExists(atPath: part.path)
        let saved = EngineState.load(from: manifest)
        if exists || FileManager.default.fileExists(atPath: manifest.path) {
            guard saved?.resource.url == job.url,
                  !exists || (try? part.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { throw CocoaError(.fileWriteFileExists) }
        }
        if !exists { try Data().write(to: part, options: .withoutOverwriting) }
        handle = try FileHandle(forWritingTo: part)
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        partialFileID = PartialFileID(info)
        if exists, plan.first?.end != nil, let saved {
            let size = try handle.seekToEnd()
            if let size = Int64(exactly: size), saved.canResume(resource, fileSize: size) {
                state = saved
                return
            }
        }
        try handle.truncate(atOffset: 0)
        try checkpoint()
    }

    func beginFullDownload(_ resource: EngineResource) throws {
        try lock.withLock {
            state = EngineState(resource: resource, segments: [.full])
            try handle.truncate(atOffset: 0)
            try save()
        }
    }

    func claimRange(active: Set<Int>) -> (index: Int, range: Range<Int64>)? {
        lock.withLock {
            while nextUnclaimedIndex < state.segments.count {
                let index = nextUnclaimedIndex
                nextUnclaimedIndex += 1
                let segment = state.segments[index]
                if let end = segment.end, segment.next < end { return (index, segment.next..<end) }
            }

            guard let index = active.max(by: { state.segments[$0].remaining < state.segments[$1].remaining })
            else { return nil }
            let segment = state.segments[index]
            guard segment.remaining >= EngineSegment.minimumSplitSize, let end = segment.end else { return nil }
            let midpoint = segment.next + segment.remaining / 2
            state.segments[index].end = midpoint
            // 只追加新段，在途请求持有的索引才能保持有效。
            let newIndex = state.segments.count
            state.segments.append(EngineSegment(start: midpoint, next: midpoint, end: end))
            nextUnclaimedIndex = state.segments.count
            return (newIndex, midpoint..<end)
        }
    }

    func write(_ data: Data, to index: Int, requestedEnd: Int64? = nil) throws -> Bool {
        try lock.withLock {
            let segment = state.segments[index]
            let (receivedEnd, overflow) = segment.next.addingReportingOverflow(Int64(data.count))
            guard !overflow, receivedEnd <= (requestedEnd ?? state.resource.total ?? Int64.max) else {
                throw EngineError.incomplete
            }
            let next = min(receivedEnd, segment.end ?? receivedEnd)
            try handle.seek(toOffset: UInt64(segment.next))
            try handle.write(contentsOf: data.prefix(Int(next - segment.next)))
            state.segments[index].next = next
            let now = ContinuousClock.now
            if now - lastSave >= .seconds(2) { try save() }
            if lastProgress.map({ now - $0 >= .milliseconds(200) }) ?? true {
                lastProgress = now
                report()
            }
            return segment.end != requestedEnd && segment.end == next
        }
    }

    func verify(_ index: Int) throws {
        try lock.withLock {
            let segment = state.segments[index]
            if let end = segment.end ?? state.resource.total, segment.next != end {
                throw EngineError.incomplete
            }
        }
    }

    func checkpoint() throws {
        try lock.withLock { try save() }
    }

    /// 访达移动目录后，打开的句柄仍指向原文件，但旧路径可能已经被别的文件占用。
    private func checkPartLocation() throws {
        guard PartialFileID(at: part) == partialFileID else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: part.path])
        }
    }

    private func save() throws {
        try handle.synchronize()
        try checkPartLocation()
        try JSONEncoder().encode(state).write(to: manifest, options: .atomic)
        lastSave = .now
    }

    func finish(at destination: URL) throws -> URL {
        try checkpoint()
        try Task.checkCancellation()
        try checkPartLocation()
        try handle.close()
        try FileManager.default.moveItem(at: part, to: destination)
        _ = unlink(manifest.path)  // 成品已交付，清单删不掉不影响结果
        lock.withLock { report() }
        return destination
    }

    private func report() {
        let received = state.segments.reduce(Int64(0)) { $0 + ($1.next - $1.start) }
        progress(DownloadProgress(received: received, total: state.resource.total, partialFileID: partialFileID))
    }
}
