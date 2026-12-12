import Darwin
import Foundation
import Testing
@testable import RainkeepCore

private func rpcFixture(_ reply: @escaping @Sendable (String, [Any]) throws -> [String: Any]) -> Aria2Client {
    Aria2Client(port: 6800, secret: "fixture") { request in
        let url = try #require(request.url)
        #expect(url.absoluteString == "http://127.0.0.1:6800/jsonrpc")
        #expect(request.httpMethod == "POST")
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["jsonrpc"] as? String == "2.0")
        let method = try #require(body["method"] as? String)
        let params = try #require(body["params"] as? [Any])
        #expect(params.first as? String == "token:fixture")
        let result = try reply(method, Array(params.dropFirst()))
        let response = HTTPURLResponse(url: url, statusCode: result["error"] == nil ? 200 : 400,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        return (try JSONSerialization.data(withJSONObject: result), response)
    }
}

@Test func aria2AddsTorrentAndPublicMetadata() async throws {
    let directory = URL(fileURLWithPath: "/tmp/stage")
    let data = Data("torrent".utf8)
    let plannedGID = "7bd26f5d2d9d4327"
    let rpc = rpcFixture { method, params in
        if method == "aria2.addTorrent" {
            #expect(params[0] as? String == data.base64EncodedString())
            #expect(params[1] as? [String] == [])
            let options = try #require(params[2] as? [String: String])
            #expect(options["dir"] == directory.path)
            #expect(options["gid"] == plannedGID)
        } else {
            #expect(method == "aria2.addUri")
            let uris = try #require(params[0] as? [String])
            let options = try #require(params[1] as? [String: Any])
            #expect(options["dir"] as? String == directory.path)
            #expect(options["gid"] as? String == plannedGID)
            if uris.first?.hasPrefix("magnet:") == true {
                #expect(options["bt-load-saved-metadata"] as? String == "true")
                #expect(options["bt-save-metadata"] as? String == "true")
                #expect(options["header"] == nil)
            } else {
                #expect(uris == ["https://example.org/123"])
                #expect(options["out"] as? String == "source.torrent")
                #expect(options["follow-torrent"] as? String == "false")
                #expect(options["follow-metalink"] as? String == "false")
                #expect(Set(options["header"] as? [String] ?? []) == ["User-Agent: test", "Cookie: fixture=yes"])
            }
        }
        return ["result": "gid"]
    }
    let web = URL(string: "https://example.org/123")!
    #expect(try await rpc.addURI(web, directory: directory, headers: ["User-Agent": "test", "Cookie": "fixture=yes"], gid: plannedGID) == "gid")
    #expect(try await rpc.addURI(URL(string: "MAGNET:?dn=test")!, directory: directory, headers: ["Cookie": "secret"], gid: plannedGID) == "gid")
    #expect(try await rpc.addTorrent(data, directory: directory, gid: plannedGID) == "gid")
}

@Test func aria2FollowsMetadataForStatusAndControls() async throws {
    let root = URL(fileURLWithPath: "/tmp/aria2-test")
    let rpc = rpcFixture { method, params in
        let gid = try #require(params.first as? String)
        switch method {
        case "aria2.tellStatus":
            let fields = try #require(params.last as? [String])
            #expect(Set(["connections", "verifiedLength", "verifyIntegrityPending"]).isSubset(of: fields))
            var result: [String: Any] = ["gid": gid, "status": "complete", "completedLength": "6000000000",
                                         "totalLength": "6000000000", "downloadSpeed": "0"]
            if gid == "metadata" {
                result["followedBy"] = ["content"]
            } else {
                #expect(gid == "content")
                result["bittorrent"] = ["mode": "multi", "info": ["name": "series"]]
            }
            return ["result": result]
        case "aria2.getFiles":
            #expect(gid == "content")
            return ["result": [["path": root.appending(path: "series/disc1/track").path],
                               ["path": root.appending(path: "series/disc2/track").path]]]
        default:
            #expect(["aria2.pause", "aria2.unpause", "aria2.forceRemove"].contains(method))
            return gid == "metadata" ? ["error": ["code": 1, "message": "already finished"]] : ["result": gid]
        }
    }
    let status = try await rpc.tellStatus("metadata")
    #expect(status.gid == "content")
    #expect(status.status == .complete)
    #expect(status.name == "series")
    #expect(status.completedLength == 6_000_000_000)
    #expect(status.totalLength == status.completedLength)
    #expect(status.downloadSpeed == 0)
    #expect(status.payload(in: root)?.path == root.appending(path: "series").path)
    #expect(status.payload(in: root.appending(path: "sibling")) == nil)
    try await rpc.pause("metadata")
    try await rpc.unpause("metadata")
    try await rpc.remove("metadata")
}

@Test func aria2RejectsRPCErrorAndUnsafePayload() async throws {
    let errorClient = rpcFixture { _, _ in ["error": ["code": 1, "message": "GID missing is not found"]] }
    let error = await #expect(throws: Aria2RPCError.self) { try await errorClient.tellStatus("missing") }
    #expect(error?.isMissingGID("missing") == true)
    #expect(error?.isInvalidTorrent == false)
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createSymbolicLink(at: dir.appending(path: "outside"), withDestinationURL: dir.deletingLastPathComponent())
    let rpc = rpcFixture { method, _ in
        if method == "aria2.getFiles" { return ["result": [["path": dir.appending(path: "outside").path]]] }
        return ["result": ["gid": "file", "status": "complete", "completedLength": "1", "totalLength": "1",
                           "downloadSpeed": "0", "bittorrent": ["mode": "single", "info": ["name": "../bad"]]]]
    }
    let result = try await rpc.tellStatus("file")
    #expect(result.name == nil)
    #expect(result.payload(in: dir) == nil)
}

private func loopbackPort(_ type: Int32 = SOCK_STREAM) throws -> Int {
    let fd = socket(AF_INET, type, 0)
    guard fd >= 0 else { throw POSIXError(.ENOTSOCK) }
    defer { close(fd) }
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    address.sin_len = UInt8(length)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let success = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
        }
    }
    guard success else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return Int(UInt16(bigEndian: address.sin_port))
}

private let bundledAria2 = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: ".build/Rainkeep.app/Contents/Helpers/aria2c")

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: bundledAria2.path), "先运行 ./scripts/make-app.sh"))
func aria2ResumesFromAnotherWebSeedOnTheSameHost() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Probes/BTMagnet/webseed_failover.py")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", fixture.path, bundledAria2.path]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: bundledAria2.path), "先运行 ./scripts/make-app.sh"))
func aria2ColdDHTQueriesBootstrapNode() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    var helpers: [Process] = []
    defer {
        for helper in helpers where helper.isRunning { helper.terminate() }
        for helper in helpers { helper.waitUntilExit() }
    }

    func start(_ name: String, options: [String]) throws -> URL {
        let dir = root.appending(path: name)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appending(path: "aria2.log")
        let helper = Process()
        helper.executableURL = bundledAria2
        helper.currentDirectoryURL = dir
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        helper.arguments = ["--no-conf", "--no-netrc", "--disable-ipv6", "--interface=lo0", "--enable-dht6=false",
                            "--stop-with-process=\(getpid())", "--dht-file-path=\(dir.appending(path: "dht.dat").path)",
                            "--dir=\(dir.path)", "--log=\(log.path)", "--log-level=info"] + options +
                           ["magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"]
        try helper.run()
        helpers.append(helper)
        return log
    }

    func observed(_ event: String, in log: URL) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if (try? String(contentsOf: log, encoding: .utf8))?.contains(event) == true { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    // 真正的 aria2 充当回环入口。空路由表若在 ping 应答前执行查找，入口只会收到 ping。
    let port = try loopbackPort(SOCK_DGRAM)
    let routerLog = try start("router", options: ["--dht-listen-port=\(port)"])
    try #require(await observed("IPv4 DHT: listening on UDP port \(port)", in: routerLog))
    _ = try start("client", options: ["--dht-entry-point=127.0.0.1:\(port)"])
    #expect(try await observed("Message received: dht query find_node", in: routerLog))
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: bundledAria2.path), "先运行 ./scripts/make-app.sh"))
func aria2LoopbackRPC() async throws {
    let port = try loopbackPort()
    let secret = UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let process = Process()
    process.executableURL = bundledAria2
    process.currentDirectoryURL = directory
    process.arguments = ["--no-conf", "--enable-rpc", "--rpc-listen-all=false", "--rpc-listen-port=\(port)",
                         "--rpc-secret=\(secret)", "--disable-ipv6", "--enable-dht=false", "--enable-dht6=false",
                         "--interface=lo0", "--seed-time=0", "--check-integrity=true", "--rpc-save-upload-metadata=false",
                         "--stop-with-process=\(ProcessInfo.processInfo.processIdentifier)", "--dir=\(directory.path)"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
    let rpc = Aria2Client(port: port, secret: secret)
    let deadline = ContinuousClock.now + .seconds(5)
    while true {
        do {
            let version = try await rpc.version()
            #expect(!version.isEmpty)
            break
        } catch let error as URLError {
            guard process.isRunning, ContinuousClock.now < deadline else { throw error }
            try await Task.sleep(for: .milliseconds(40))
        }
    }
    await #expect(throws: Aria2RPCError.self) { try await rpc.tellStatus("0000000000000001") }
    let invalid = await #expect(throws: Aria2RPCError.self) {
        try await rpc.addTorrent(Data("<html>login</html>".utf8), directory: directory)
    }
    #expect(invalid?.isInvalidTorrent == true)

    // 无 tracker 的私有种子，album/one 和 album/two 的内容分别是 x、y，直接用已有文件验片。
    let metadata = try #require(Data(base64Encoded: """
        ZDQ6aW5mb2Q1OmZpbGVzbGQ2Omxlbmd0aGkxZTQ6cGF0aGwzOm9uZWVlZDY6bGVuZ3RoaTFlNDpwYXRobDM6dHdvZWVl
        NDpuYW1lNTphbGJ1bTEyOnBpZWNlIGxlbmd0aGkxNjM4NGU2OnBpZWNlczIwOl+EWZgvn2GfSw2a8lQqIIblakvvNzpw
        cml2YXRlaTFlZWU=
        """, options: .ignoreUnknownCharacters))
    let album = directory.appending(path: "album")
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: album.appending(path: "one"))
    try Data("y".utf8).write(to: album.appending(path: "two"))
    let gid = try await rpc.addTorrent(metadata, directory: directory)
    let finish = ContinuousClock.now + .seconds(5)
    var status = try await rpc.tellStatus(gid)
    while [.active, .waiting].contains(status.status), ContinuousClock.now < finish {
        try await Task.sleep(for: .milliseconds(40))
        status = try await rpc.tellStatus(gid)
    }
    #expect(status.status == .complete)
    #expect(status.isDirectory)
    #expect(status.completedLength == 2)
    #expect(status.payload(in: directory)?.path == album.path)
}

@Test(arguments: ["2", "6", "19", "29", "9", "24", "27"])
func aria2RetriesNetworkErrorsOnly(_ code: String) async throws {
    let rpc = rpcFixture { _, _ in
        ["result": ["gid": "sample", "status": "error", "totalLength": "0", "completedLength": "0",
                    "downloadSpeed": "0", "errorCode": code, "errorMessage": "fixture"]]
    }
    let status = try await rpc.tellStatus("sample")
    #expect(Retry.isTransient(status.failure) == ["2", "6", "19", "29"].contains(code))
    let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let unchanged = status.failure(in: missing, language: .zh)
    #expect(unchanged.localizedDescription == status.failure.localizedDescription)
    #expect(Retry.isTransient(unchanged) == Retry.isTransient(status.failure))
}

@Test(arguments: ["17", "1"])
func aria2LocalizesWriteFailureOnlyWhenDownloadLocationIsUnavailable(_ code: String) async throws {
    let raw = "Write disk cache flush failure index=2928"
    let rpc = rpcFixture { _, _ in
        ["result": ["gid": "sample", "status": "error", "totalLength": "100", "completedLength": "20",
                    "downloadSpeed": "0", "errorCode": code, "errorMessage": raw]]
    }
    let status = try await rpc.tellStatus("sample")
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    let stage = root.appending(path: "downloads")
    try files.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    #expect(status.failure(in: stage, language: .zh).localizedDescription == raw)
    try files.moveItem(at: stage, to: root.appending(path: "offline"))
    let zh = status.failure(in: stage, language: .zh)
    let en = status.failure(in: stage, language: .en)
    #expect(zh.localizedDescription == "下载位置不可用，请检查磁盘后重试")
    #expect(en.localizedDescription == "Download location unavailable. Check the drive and try again.")
    #expect(!Retry.isTransient(zh))
}
