import Foundation
@testable import RainkeepCore

enum RainkeepApp { static let mainWindow = "main" }

// 在本地回放暂停、延迟 removed 和 GID 消失。Store 的调度、取消、删除及落盘走正式路径。
private actor RemovalRPC {
    var states: [String: String] = [:]
    var requested: Set<String> = []
    var publishedFile: String?

    func complete(_ gid: String, file: URL) {
        publishedFile = file.path
        states[gid] = "complete"
    }

    func acknowledge(_ gid: String) {
        states[gid] = states[gid] == "paused" ? nil : "removed"
    }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        guard let url = request.url, let body = request.httpBody,
              let call = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = call["method"] as? String, let params = call["params"] as? [Any] else { throw URLError(.badURL) }
        var reply: [String: Any] = [:]
        let gid = params.dropFirst().first as? String ?? ""
        switch method {
        case "aria2.getVersion": reply["result"] = ["version": "1.37.0"]
        case "aria2.addUri", "aria2.addTorrent":
            guard let options = params.last as? [String: String], let planned = options["gid"] else { throw URLError(.badURL) }
            states[planned] = "active"
            reply["result"] = planned
        case "aria2.tellStatus":
            if let status = states[gid] {
                var result: [String: Any] = ["gid": gid, "status": status, "totalLength": "0", "completedLength": "0", "downloadSpeed": "0"]
                if status == "complete" { result["bittorrent"] = ["mode": "multi", "info": ["name": "album"]] }
                reply["result"] = result
            } else { reply["error"] = ["code": 1, "message": "GID \(gid) is not found"] }
        case "aria2.getFiles": reply["result"] = [["path": publishedFile ?? ""]]
        case "aria2.pause": states[gid] = "paused"; reply["result"] = gid
        case "aria2.forceRemove": requested.insert(gid); reply["result"] = gid
        default: throw URLError(.unsupportedURL)
        }
        return (try JSONSerialization.data(withJSONObject: reply), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@main @MainActor
private enum Probe {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func until(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func run() async throws {
        let root = Bundle.main.bundleURL
        guard root.lastPathComponent.hasPrefix("bt-magnet-probe.") else { throw CocoaError(.fileReadInvalidFileName) }
        let fm = FileManager.default
        let state = root.appending(path: "state.json")
        var settings = AppSettings()
        settings.downloadDir = root.appending(path: "download")
        settings.notify = false
        settings.maxActive = 3
        try fm.createDirectory(at: settings.downloadDir, withIntermediateDirectories: true)
        try SavedState(items: [], settings: settings, categories: nil, learner: nil).encoded().write(to: state)
        let store = DownloadStore(stateFile: state)
        let rpc = CommandLine.arguments.last == "delete-live" ? nil : RemovalRPC()
        if let rpc {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/cat")
            process.standardInput = Pipe()
            try process.run()
            store.aria2 = BTDaemon(process: process, client: Aria2Client(port: 1, secret: "fixture") { try await rpc.send($0) })
        }
        defer { store.aria2?.stop() }
        var urls = (1...4).map { URL(string: "magnet:?xt=urn:btih:" + String(repeating: String($0), count: 40))! }
        urls[1] = root.appending(path: "episode.torrent")
        try Data("d4:infod6:lengthi1e4:name7:episode12:piece lengthi16384e6:pieces20:000000000000000000007:privatei1eee".utf8)
            .write(to: urls[1])
        let ids = store.add(urls: urls)
        let bt = BTDownload(stagingRoot: settings.downloadDir, chosenFolder: nil)
        try await until {
            for id in ids.prefix(3) {
                guard let transfer = store.btTransfers[id],
                      (try? await transfer.daemon.client.tellStatus(transfer.gid))?.status == .active else { return false }
            }
            return true
        }
        if rpc != nil {
            let file = bt.stagingDirectory(for: ids[1]).appending(path: "episode")
            try Data([1]).write(to: file)
            try Data([1]).write(to: file.appendingPathExtension("aria2"))
        }
        let sibling = bt.stagingDirectory(for: ids[2])
        let marker = sibling.appending(path: ".keep")
        try Data([1]).write(to: marker)
        let queued = bt.stagingDirectory(for: ids[3])
        try fm.createDirectory(at: queued, withIntermediateDirectories: true)
        guard store.items.last?.status == .queued else { throw CocoaError(.fileReadUnknown) }
        store.remove(ids[3])
        try await until { !fm.fileExists(atPath: queued.path) }
        store.handle(root.appending(path: "missing.torrent"))
        guard let failed = store.items.last, failed.status == .failed else { throw CocoaError(.fileReadUnknown) }
        let failedStage = bt.stagingDirectory(for: failed.id)
        try fm.createDirectory(at: failedStage, withIntermediateDirectories: true)
        store.remove(failed.id)
        try await until { !fm.fileExists(atPath: failedStage.path) }

        store.toggle(ids[0])
        try await until { store.jobs[ids[0]] == nil && store.items.first?.status == .paused }
        for id in ids.prefix(2) {
            guard let item = store.items.first(where: { $0.id == id }), let transfer = store.btTransfers[id],
                  try await transfer.daemon.client.tellStatus(transfer.gid).status == (id == ids[0] ? .paused : .active)
            else { throw CocoaError(.fileReadUnknown) }
            let stage = bt.stagingDirectory(for: id)
            store.remove(id)
            if let rpc {
                try await until { await rpc.requested.contains(transfer.gid) }
                let pending = try SavedState.restore(from: Data(contentsOf: state))
                guard fm.fileExists(atPath: stage.path), pending.items.contains(where: { $0.id == id && $0.status == .paused })
                else { throw CocoaError(.fileNoSuchFile) }
                // 在引擎确认停止前模拟外置卷掉线，挂回后须能用保留下来的原种清理。
                let offline = root.appending(path: "offline")
                if id == ids[1] { try fm.moveItem(at: settings.downloadDir, to: offline) }
                await rpc.acknowledge(transfer.gid)
                if id == ids[1] {
                    try await until { store.items.contains { $0.id == id && $0.status == .failed } }
                    let saved = try SavedState.restore(from: Data(contentsOf: state))
                    let source = root.appending(path: BTDownload.torrentDirectoryPath(for: id) + "/source.torrent")
                    try fm.moveItem(at: offline, to: settings.downloadDir)
                    guard saved.items.contains(where: { $0.id == id && $0.status == .failed }),
                          fm.fileExists(atPath: source.path), fm.fileExists(atPath: stage.appending(path: "episode.aria2").path)
                    else { throw CocoaError(.fileReadUnknown) }
                    store.remove(id)
                    try await until { !fm.fileExists(atPath: source.path) }
                    print("offline: retained task, source and checkpoint until retry")
                }
            }
            try await until {
                guard !fm.fileExists(atPath: stage.path),
                      let saved = try? SavedState.restore(from: Data(contentsOf: state)) else { return false }
                return !saved.items.contains(where: { $0.id == id })
            }
            let saved = try SavedState.restore(from: Data(contentsOf: state))
            guard !saved.items.contains(where: { $0.id == id }), try Data(contentsOf: marker) == Data([1]),
                  store.items.contains(where: { $0.id == ids[2] && $0.status == .downloading }) else { throw CocoaError(.fileReadUnknown) }
            print("\(item.status.rawValue): UUID removed after acknowledgement; sibling preserved")
        }
        print("queued and failed: UUID removed")
        if let rpc {
            guard let transfer = store.btTransfers[ids[2]] else { throw CocoaError(.fileReadUnknown) }
            let album = sibling.appending(path: "album")
            let file = album.appending(path: "track")
            try fm.createDirectory(at: album, withIntermediateDirectories: false)
            try Data([7]).write(to: file)
            await rpc.complete(transfer.gid, file: file)
            try await until { store.items.contains { $0.id == ids[2] && $0.status == .completed } }
            store.clearCompleted()
            store.syncWithFolder()
            guard store.items.count == 1, store.items.first?.id == ids[2], store.items.first?.bt?.isDirectory == true
            else { throw CocoaError(.fileReadUnknown) }
            print("multi-file: clear before first scan preserved completed task")
        }
    }
}
