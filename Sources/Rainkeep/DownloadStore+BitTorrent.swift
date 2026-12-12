// aria2 的 GID 只在本次进程内有效，重开后用原种子和暂存目录里的 .aria2 续传。
import Foundation
import RainkeepCore

@MainActor
final class BTDaemon {
    let process: Process
    let client: Aria2Client
    private var ready = false

    init(process: Process, client: Aria2Client) {
        self.process = process
        self.client = client
    }

    convenience init(in directory: URL) throws {
        let port = Int.random(in: 49152...65535)
        let secret = UUID().uuidString
        self.init(process: Process(), client: Aria2Client(port: port, secret: secret))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        process.executableURL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/aria2c")
        process.currentDirectoryURL = directory
        process.arguments = [
            "--no-conf", "--no-netrc", "--enable-rpc", "--rpc-listen-all=false", "--disable-ipv6=true",
            "--rpc-listen-port=\(port)", "--rpc-secret=\(secret)", "--stop-with-process=\(getpid())",
            "--seed-time=0", "--continue=true", "--check-integrity=true", "--auto-save-interval=1", "--max-concurrent-downloads=8",
            "--rpc-save-upload-metadata=false", "--rpc-max-request-size=\(BitTorrent.rpcMaxRequestSize)", "--auto-file-renaming=false",
            // DHT 查询并行名额有限，尽早把无响应的节点让给下一批候选。
            "--dht-file-path=\(directory.appending(path: "dht.dat").path)", "--dht-entry-point=dht.libtorrent.org:25401",
            "--dht-message-timeout=3",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func waitUntilReady() async throws {
        if ready { return }
        let deadline = ContinuousClock.now + .seconds(5)
        while process.isRunning && ContinuousClock.now < deadline {
            do {
                _ = try await client.version()
                ready = true
                return
            } catch {
                try await Task.sleep(for: .milliseconds(75))
            }
        }
        stop()
        throw CocoaError(.executableLoad)
    }

    func stop() {
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()  // 等控制文件落盘，立即重开也不会有两个写入者。
        }
    }
}

struct BTTransfer {
    let daemon: BTDaemon
    var gid: String
    let fetchingTorrent: Bool
}

private extension DownloadItem {
    mutating func setPayloadName(_ name: String, isDirectory: Bool) {
        self.name = name
        bt?.isDirectory = isDirectory
        let origin = (features ?? []).filter { $0.hasPrefix("page:") || $0.hasPrefix("site:") || $0.hasPrefix("path:") }
        let named = LearnFeatures.make(url: nil, referrer: nil, fileName: name)
        features = origin + named.filter { !isDirectory || !$0.hasPrefix("ext:") }
    }
}

extension DownloadStore {
    private var btStateDirectory: URL? {
        stateFile?.deletingLastPathComponent().resolvingSymlinksInPath()
    }

    private func torrentDirectory(_ id: UUID) throws -> URL {
        guard let btStateDirectory else { throw CocoaError(.fileNoSuchFile) }
        return btStateDirectory.appending(path: BTDownload.torrentDirectoryPath(for: id), directoryHint: .isDirectory)
    }

    func importTorrent(_ file: URL, for id: UUID) throws {
        let directory = try torrentDirectory(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try BitTorrent.metadata(at: file).write(to: directory.appending(path: "source.torrent"), options: .atomic)
    }

    func cacheTorrent(_ url: URL, headers: [String: String], for id: UUID) async throws {
        let directory = try torrentDirectory(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await BitTorrent.downloadMetadata(url, to: directory.appending(path: "source.torrent"), headers: headers)
    }

    func cleanBTFiles(_ item: DownloadItem) async throws {
        guard let bt = item.bt else { return }
        let directory = try torrentDirectory(item.id)
        let stateDirectory = item.status == .completed ? nil : btStateDirectory
        // 原种是确认暂存文件归属的依据，清理失败时保留它供下次重试。
        _ = try await Task.detached {
            try bt.removeStagingDirectory(for: item.id, source: item.url, stateDirectory: stateDirectory)
        }.value
        try removeBTDirectory(directory)
    }

    private func removeBTDirectory(_ dir: URL) throws {
        do { try FileManager.default.removeItem(at: dir) }
        catch CocoaError.fileNoSuchFile { }
    }

    func runBT(_ id: UUID, url: URL) async throws {
        guard let item = items.first(where: { $0.id == id }), let bt = item.bt else { throw CancellationError() }
        let directory = try torrentDirectory(id)
        let stage = bt.stagingDirectory(for: id)
        let source = directory.appending(path: "source.torrent")
        let incoming = directory.appending(path: "incoming", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        let daemon: BTDaemon
        do {
            if let aria2, aria2.process.isRunning {
                daemon = aria2
            } else {
                daemon = try BTDaemon(in: directory.deletingLastPathComponent())
                aria2 = daemon
            }
            try await daemon.waitUntilReady()
        } catch {
            try Task.checkCancellation()
            let message = language.pick("无法启动 BT 引擎：", "Couldn't start the BT engine: ") + error.localizedDescription
            throw NSError(domain: "aria2", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        if btTransfers[id]?.daemon !== daemon { btTransfers[id] = nil }

        while true {
            try Task.checkCancellation()
            if btTransfers[id] == nil {
                try await submitBT(id, url: url, daemon: daemon, source: source, stage: stage, incoming: incoming)
                try Task.checkCancellation()
            }
            guard let transfer = btTransfers[id] else { throw CancellationError() }
            let status: Aria2Status
            do { status = try await daemon.client.tellStatus(transfer.gid) }
            catch let error as Aria2RPCError where error.isMissingGID(transfer.gid) {
                // 上次提交超时且引擎确认没有此 GID，才允许重新提交。
                btTransfers[id] = nil
                continue
            }
            btTransfers[id]?.gid = status.gid
            try Task.checkCancellation()
            applyBTProgress(status, to: id, fetchingTorrent: transfer.fetchingTorrent)
            switch status.status {
            case .active, .waiting:
                break
            case .paused:
                try await daemon.client.unpause(status.gid)
            case .complete:
                if transfer.fetchingTorrent {
                    let file = incoming.appending(path: "source.torrent")
                    do { _ = try BitTorrent.metadata(at: file) }
                    catch {
                        btTransfers[id] = nil
                        try removeBTDirectory(incoming)
                        throw error
                    }
                    try files.moveItem(at: file, to: source)
                    btTransfers[id] = nil
                    continue
                }
                guard let payload = status.payload(in: stage) else { throw CocoaError(.fileReadCorruptFile) }
                try publishBT(payload, for: id)
                btTransfers[id] = nil
                finish(id)
                do {
                    _ = try await Task.detached { try bt.removeStagingDirectory(for: id, source: url) }.value
                } catch { showToast(describe(error), long: true) }
                return
            case .error, .removed:
                btTransfers[id] = nil
                throw status.failure(in: transfer.fetchingTorrent ? incoming : stage, language: language)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    // 先比较再写回，避免 aria2 连续返回相同进度时通知整个任务列表。
    func applyBTProgress(_ status: Aria2Status, to id: UUID, fetchingTorrent: Bool = false) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[i]
        let message = status.progressMessage(language, fetchingTorrent: fetchingTorrent)
        // 种子文件和磁力元数据的大小不能拿来覆盖已保存的正文进度。
        let payload = !fetchingTorrent && status.isPayload
        let name = payload ? status.name : nil
        let renamed = name != nil && (item.name != name || item.bt?.isDirectory != status.isDirectory)
        let received = payload ? status.completedLength : item.received
        let size = payload ? status.totalLength : item.size
        let speed = payload ? Double(status.downloadSpeed) : 0
        guard renamed || item.received != received || item.size != size || item.speed != speed || item.message != message else { return }
        if renamed, let name { item.setPayloadName(name, isDirectory: status.isDirectory) }
        item.received = received
        item.size = size
        item.speed = speed
        item.message = message
        items[i] = item
    }

    private func submitBT(_ id: UUID, url: URL, daemon: BTDaemon, source: URL, stage: URL, incoming: URL) async throws {
        let files = FileManager.default
        if let pending = btImports[id] {
            defer { btImports[id] = nil }
            do { try await pending.value }
            catch where pending.isCancelled { }
            try Task.checkCancellation()
        }
        let magnet = url.scheme?.lowercased() == "magnet"
        if url.isFileURL && !files.fileExists(atPath: source.path) { try importTorrent(url, for: id) }
        let requestHeaders = headers[id] ?? [:]
        var fetch = !magnet && !files.fileExists(atPath: source.path)
        if fetch, BitTorrent.requiresScopedHeaders(requestHeaders) {
            // aria2 在跨站重定向中会重发自定义头；有凭据的描述文件按站点隔离，负载仍交给 aria2。
            try await cacheTorrent(url, headers: requestHeaders, for: id)
            fetch = false
        }
        if fetch { try files.createDirectory(at: incoming, withIntermediateDirectories: true) }
        let data = magnet || fetch ? nil : try BitTorrent.metadata(at: source)
        try Task.checkCancellation()
        // 在发出请求前登记 GID；即使提交响应丢失，重试、暂停和删除仍找得到原任务。
        let gid = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
        btTransfers[id] = BTTransfer(daemon: daemon, gid: gid, fetchingTorrent: fetch)
        do {
            let accepted = try await Task {
                if let data { return try await daemon.client.addTorrent(data, directory: stage, gid: gid) }
                if magnet { return try await daemon.client.addURI(url, directory: stage, gid: gid) }
                return try await daemon.client.addURI(url, directory: incoming, headers: requestHeaders, gid: gid)
            }.value
            btTransfers[id]?.gid = accepted
        } catch let error as Aria2RPCError {
            btTransfers[id] = nil
            // 临时登录页或损坏的本地副本，下次重试重新导入。
            if error.isInvalidTorrent && data != nil { try files.removeItem(at: source) }
            throw error
        }
    }

    /// 元数据刚好完成时，暂停或删除要落在新 GID 上。等停止后再清暂存文件。
    func stopBT(_ id: UUID, removing: Bool) async throws {
        guard let transfer = btTransfers[id] else { return }
        let daemon = transfer.daemon
        var gid = transfer.gid
        var requested: String?
        while daemon.process.isRunning {
            let status: Aria2Status
            do { status = try await daemon.client.tellStatus(gid) }
            catch where !daemon.process.isRunning { break }
            catch let error as Aria2RPCError where error.isMissingGID(gid) { break }
            gid = status.gid
            btTransfers[id]?.gid = gid
            switch status.status {
            case .complete, .removed, .error:
                if removing { btTransfers[id] = nil }
                return
            case .paused where !removing:
                return
            default:
                if requested != status.gid {
                    do {
                        if removing { try await daemon.client.remove(status.gid) }
                        else { try await daemon.client.pause(status.gid) }
                        requested = status.gid
                    } catch {
                        let next = try await daemon.client.tellStatus(status.gid)
                        if next.gid == status.gid && next.status == status.status { throw error }
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        btTransfers[id] = nil
    }

    private func publishBT(_ payload: URL, for id: UUID) throws {
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        let files = FileManager.default
        var item = items[i]
        let values = try payload.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
        // 成品放在可见目录，扫描器才能在访达改名、挪动之后认回它。
        let name = String(payload.lastPathComponent.drop(while: { $0 == "." }))
        guard !name.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
        item.setPayloadName(name, isDirectory: values.isDirectory == true)
        if settings.learn && item.autoSorted != false {
            item.group = learner.suggest(item.features ?? [], in: categories)?.category
            item.autoSorted = item.group == nil ? nil : true
        }
        let dir = directory(for: item)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        // 磁盘上的重名始终保留，只有当前任务自己的预留名可以复用。
        let target = dir.appending(path: Naming.uniqueName(name, taken: takenNames(in: dir, excluding: id)))
        try files.moveItem(at: payload, to: target)
        item.destination = target
        item.name = target.lastPathComponent
        item.inode = FolderScan.inode(of: target)
        if let inode = item.inode, target.standardizedFileURL.pathComponents.starts(with: settings.downloadDir.standardizedFileURL.pathComponents) {
            fileIDs[inode] = id
            // 下一次文件夹扫描前也不能清掉这条记录，否则多文件成品会被当成普通分类。
            mirrored.insert(id)
        }
        item.guessedName = nil
        items[i] = item
    }
}
