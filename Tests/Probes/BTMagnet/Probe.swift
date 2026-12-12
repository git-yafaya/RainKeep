import Foundation
import RainkeepCore

// 只提供视图源码引用的窗口名，探针不创建窗口。
enum RainkeepApp { static let mainWindow = "main" }

@main @MainActor
enum Probe {
    static let magnet = "magnet:?xt=urn:btih:D38BFF48AE4427CC596C56CEB713947E1E502220&dn=ubuntu-26.10-live-server-amd64.iso&tr=https%3A%2F%2Ftorrent.ubuntu.com%2Fannounce&tr=https%3A%2F%2Fipv6.torrent.ubuntu.com%2Fannounce"
    enum Phase: String { case magnet, A, B }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard root.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path,
              root.lastPathComponent.hasPrefix("bt-magnet-probe."),
              let phase = Phase(rawValue: CommandLine.arguments.last ?? "") else { throw CocoaError(.fileReadInvalidFileName) }
        let state = root.appending(path: "state.json")
        let checkpoint = root.appending(path: "before-exit.txt")
        if phase != .B {
            var settings = AppSettings()
            settings.notify = false
            settings.downloadDir = root.appending(path: "download")
            try FileManager.default.createDirectory(at: settings.downloadDir, withIntermediateDirectories: true)
            try SavedState(items: [], settings: settings, categories: nil, learner: nil).encoded().write(to: state)
        }
        let store = DownloadStore(stateFile: state)
        if phase == .B {
            guard let item = store.items.first, let bt = item.bt else { throw CocoaError(.fileReadCorruptFile) }
            let stage = bt.stagingDirectory(for: item.id)
            let control = try FileManager.default.contentsOfDirectory(atPath: stage.path).contains { $0.hasSuffix(".aria2") }
            FileHandle.standardOutput.write(Data("phase=B restore id=\(item.id) controlFile=\(control)\n".utf8))
            guard control else { throw CocoaError(.fileReadNoSuchFile) }
        }
        store.start()
        let id: UUID
        var baseline: Int64 = 0
        switch phase {
        case .magnet:
            guard let added = store.add(urls: Naming.parseDownloadLinks(magnet), revealing: true).first else { throw URLError(.badURL) }
            id = added
        case .A:
            store.handle(root.appending(path: "debian.torrent"))
            guard let added = store.items.first else { throw URLError(.badURL) }
            id = added.id
        case .B:
            guard let existing = store.items.first, let bytes = Int64(try String(contentsOf: checkpoint, encoding: .utf8)), bytes > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            id = existing.id
            baseline = bytes
        }
        // 与 applicationWillTerminate 使用同一收尾路径；A 退出后由另一个进程读取相同存盘。
        defer { store.aria2?.stop() }
        let exitAt = Int64(CommandLine.arguments[2]) ?? 4 * 1024 * 1024
        let result = Task { try await observe(store, id: id, phase: phase, baseline: baseline, exitAt: exitAt) }
        let signals = [SIGHUP, SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { result.cancel() }
            source.resume()
            return source
        }
        defer { for source in signals { source.cancel() } }
        let outcome = await result.result
        if phase == .A, case .success(let bytes) = outcome {
            try String(bytes).write(to: checkpoint, atomically: true, encoding: .utf8)
            return
        }
        store.remove(id)
        let deadline = ContinuousClock.now + .seconds(5)
        while store.btTransfers[id] != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try outcome.get()
    }

    static func observe(_ store: DownloadStore, id: UUID, phase: Phase, baseline: Int64, exitAt: Int64) async throws -> Int64 {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let start = ContinuousClock.now
        var lastPrint = start - .seconds(5)
        var previousMode = ""
        var reportedGID: String?
        var sawFreshData = false
        var restored: Int64?
        var recoveredBeforeTraffic = false
        let keys = ["gid", "status", "completedLength", "downloadSpeed", "connections", "numSeeders",
                    "verifiedLength", "verifyIntegrityPending", "bittorrent"] + (phase == .magnet ? ["bitfield"] : [])
        while ContinuousClock.now < start + .seconds(480) {
            try await Task.sleep(for: .milliseconds(200))
            guard let item = store.items.first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
            if item.status == .failed {
                throw NSError(domain: "BTProbe", code: 1, userInfo: [NSLocalizedDescriptionKey: item.message ?? "aria2"])
            }
            guard let transfer = store.btTransfers[id], let args = transfer.daemon.process.arguments else { continue }
            func option(_ key: String) -> String? {
                let prefix = "--" + key + "="
                return args.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            }
            guard let port = option("rpc-listen-port"), let token = option("rpc-secret"),
                  let endpoint = URL(string: "http://127.0.0.1:" + port + "/jsonrpc") else { throw URLError(.badURL) }

            // 探针只发送 system.multicall，helper 日志中的其他顶层方法全部来自 Store。
            func query(_ method: String, _ params: [Any]) -> [String: Any] {
                ["methodName": "aria2." + method, "params": ["token:" + token] + params]
            }
            var queries = [query("tellActive", [["gid"]]), query("tellWaiting", [0, 8, ["gid"]]),
                           query("tellStopped", [0, 8, ["gid"]]), query("tellStatus", [transfer.gid, keys])]
            let needsOptions = reportedGID != transfer.gid
            if needsOptions { queries.append(query("getOption", [transfer.gid])) }
            let sampleSources = ContinuousClock.now - lastPrint >= .seconds(5)
            if sampleSources {
                queries += [query("getPeers", [transfer.gid]), query("getServers", [transfer.gid])]
            }
            var request = URLRequest(url: endpoint, timeoutInterval: 5)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": "probe", "method": "system.multicall", "params": [queries]
            ])
            let (data, _) = try await session.data(for: request)
            guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = reply["result"] as? [Any], rows.count == queries.count else { throw URLError(.cannotParseResponse) }
            // 提交时先登记 GID；刚登记的任务可能还没有到达 aria2。
            guard let row = (rows[3] as? [[String: Any]])?.first else { continue }
            if needsOptions, let options = (rows[4] as? [[String: Any]])?.first {
                let sameDir = options["dir"] as? String == item.bt?.stagingDirectory(for: id).path
                let selected = ["continue", "check-integrity", "index-out", "select-file"].map {
                    "\($0)=\(options[$0] ?? "-")"
                }.joined(separator: " ")
                FileHandle.standardOutput.write(Data("phase=\(phase.rawValue) id=\(id) stageMatches=\(sameDir) \(selected)\n".utf8))
                reportedGID = transfer.gid
            }
            func queueSize(_ index: Int) -> Int { (rows[index] as? [[[String: Any]]])?.first?.count ?? 0 }
            func field(_ key: String) -> String { row[key] as? String ?? "-" }
            guard let count = Int64(field("completedLength")) else { throw URLError(.cannotParseResponse) }
            let mode = (row["bittorrent"] as? [String: Any])?["mode"] as? String ?? "metadata"
            let payload = mode == "single" || mode == "multi"
            let verifying = row["verifiedLength"] != nil || field("verifyIntegrityPending") == "true"
            let live = (Int64(field("downloadSpeed")) ?? 0) > 0
            let fresh = payload && !verifying && live && count > 0
            var success = false
            switch phase {
            case .magnet:
                // 第一批字节可能还未凑够一个分片，Store 的进度也可能晚一轮才更新。
                let hasPiece = (row["bitfield"] as? String)?.contains { $0.isHexDigit && $0 != "0" } == true
                success = payload && hasPiece && min(count, item.received) > 0
            case .A: success = fresh && count >= exitAt
            case .B:
                if payload, !verifying, !live, field("status") == "active", count >= baseline { recoveredBeforeTraffic = true }
                // 退出前还有在途数据；恢复校验后，在两个有网速的样本之间确认 Store 和引擎都向前走了。
                if fresh {
                    guard recoveredBeforeTraffic && count >= baseline else {
                        throw NSError(domain: "BTProbe", code: 2, userInfo: [NSLocalizedDescriptionKey:
                            "未在接收新数据前观察到上次退出的 \(baseline) 字节，无法确认续传"])
                    }
                    if let restored { success = min(count, item.received) > restored }
                    else { restored = max(baseline, count) }
                }
            }
            if success || (fresh && !sawFreshData) || mode != previousMode || sampleSources {
                let elapsed = Int((ContinuousClock.now - start) / .seconds(1))
                var line = "phase=\(phase.rawValue) t=\(elapsed)s store=\(item.status.rawValue) received=\(item.received) gid=\(transfer.gid) mode=\(mode) status=\(field("status")) completedLength=\(count) downloadSpeed=\(field("downloadSpeed")) connections=\(field("connections")) numSeeders=\(field("numSeeders")) verifiedLength=\(field("verifiedLength")) verifyIntegrityPending=\(field("verifyIntegrityPending")) active=\(queueSize(0)) waiting=\(queueSize(1)) stopped=\(queueSize(2))"
                if sampleSources {
                    let peers = (rows[rows.count - 2] as? [[[String: String]]])?.first ?? []
                    let withPieces = peers.filter { $0["bitfield"]?.contains(where: { $0 != "0" }) == true }
                    let servers = (rows[rows.count - 1] as? [[[String: Any]]])?.first ?? []
                    let webSeeds = servers.flatMap { $0["servers"] as? [[String: String]] ?? [] }
                    line += " peersWithPieces=\(withPieces.count) unchokedWithPieces=\(withPieces.filter { $0["peerChoking"] == "false" }.count) webSeeds=\(webSeeds.count)"
                }
                FileHandle.standardOutput.write(Data((line + "\n").utf8))
                previousMode = mode
                lastPrint = .now
            }
            if fresh { sawFreshData = true }
            if success { return count }
        }
        throw URLError(.timedOut)
    }
}
