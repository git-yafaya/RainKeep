import Foundation

public struct Aria2Status: Decodable, Sendable {
    public enum State: String, Decodable, Sendable {
        case active, waiting, paused, complete, error, removed
    }

    fileprivate struct File: Decodable, Sendable { let path: String }
    private struct Torrent: Decodable, Sendable {
        struct Info: Decodable, Sendable { let name: String }
        let mode: String?
        let info: Info?
    }

    public let gid: String
    public let status: State
    public let errorMessage: String?
    private let errorCode: String?
    fileprivate let followedBy: [String]?
    private let bittorrent: Torrent?
    private let total, completed, speed: String
    private let connections, verifiedLength, verifyIntegrityPending: String?
    fileprivate var files: [File]?

    private enum CodingKeys: String, CodingKey {
        case gid, status, errorMessage, errorCode, followedBy, bittorrent, files
        case connections, verifiedLength, verifyIntegrityPending
        case total = "totalLength", completed = "completedLength", speed = "downloadSpeed"
    }

    public var totalLength: Int64 { Int64(total) ?? 0 }
    public var completedLength: Int64 { Int64(completed) ?? 0 }
    public var downloadSpeed: Int64 { Int64(speed) ?? 0 }
    public var failure: any Error {
        let reason = [NSLocalizedDescriptionKey: errorMessage.flatMap { $0.isEmpty ? nil : $0 } ?? "aria2"]
        switch errorCode {
        case "2": return URLError(.timedOut, userInfo: reason)
        case "6": return URLError(.networkConnectionLost, userInfo: reason)
        case "19": return URLError(.dnsLookupFailed, userInfo: reason)
        case "29": return EngineError.status(503)
        default: return NSError(domain: "aria2", code: Int(errorCode ?? "") ?? 1, userInfo: reason)
        }
    }

    /// aria2 的写缓存失败也可能是磁盘已满，仅在实际写入目录不可用时替换错误说明。
    public func failure(in directory: URL, language: Language) -> any Error {
        let error = failure
        let code = Int(errorCode ?? "") ?? 1
        guard status == .error, (15...18).contains(code) || errorMessage?.hasPrefix("Write disk cache flush failure") == true
        else { return error }
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        if files.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue,
           files.isWritableFile(atPath: directory.path) { return error }
        let message = language.pick("下载位置不可用，请检查磁盘后重试", "Download location unavailable. Check the drive and try again.")
        return NSError(domain: "aria2", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
    public var name: String? { BitTorrent.safeName(bittorrent?.info?.name) }
    public var isPayload: Bool { bittorrent?.mode == "single" || bittorrent?.mode == "multi" }
    public var isDirectory: Bool { bittorrent?.mode == "multi" }

    /// 连接数可能包含还没握手的节点和 HTTP 镜像，不能据此断言有多少人在做种。
    public func progressMessage(_ language: Language, fetchingTorrent: Bool) -> String? {
        if status == .waiting { return language.pick("等待 BT 引擎…", "Waiting for the BT engine…") }
        guard status == .active else { return nil }
        if fetchingTorrent { return language.pick("正在下载种子文件…", "Downloading torrent file…") }
        if !isPayload { return language.pick("正在获取种子信息…", "Fetching torrent metadata…") }
        if verifyIntegrityPending == "true" { return language.pick("等待校验…", "Waiting to verify…") }
        if verifiedLength != nil { return language.pick("正在校验文件…", "Verifying files…") }
        guard downloadSpeed == 0, let count = connections.flatMap(Int.init) else { return nil }
        if count == 0 { return language.pick("正在寻找下载源…", "Looking for sources…") }
        return language.pick("等待数据（\(count) 个连接）", "Waiting for data (\(count) \(count == 1 ? "connection" : "connections"))")
    }

    /// aria2 会转义种子内的名字，交付时用实际文件清单确定暂存目录下的唯一成品。
    public func payload(in directory: URL) -> URL? {
        guard isPayload, let files, !files.isEmpty else { return nil }
        let base = directory.standardizedFileURL.pathComponents
        var root: String?
        for file in files {
            guard file.path.hasPrefix("/") else { return nil }
            let parts = URL(fileURLWithPath: file.path).standardizedFileURL.pathComponents
            let relative = parts.dropFirst(base.count)
            guard parts.starts(with: base), let name = BitTorrent.safeName(relative.first),
                  (bittorrent?.mode == "single" ? relative.count == 1 : relative.count > 1),
                  root == nil || root == name else { return nil }
            root = name
        }
        guard let root else { return nil }
        let result = directory.appending(path: root)
        let actual = result.resolvingSymlinksInPath().standardizedFileURL
        let expected = directory.resolvingSymlinksInPath().appending(path: root).standardizedFileURL
        return actual.path == expected.path ? result : nil
    }
}

public struct Aria2RPCError: Decodable, LocalizedError, Equatable {
    let code: Int
    let message: String
    public var errorDescription: String? { message }

    /// RPC 把解析失败、GID 不存在等都报为 code 1，只把能认出的描述文件错误交给上层重新获取。
    public var isInvalidTorrent: Bool {
        code == 1 && (message == "Bencode decoding failed" || message == "torrent file does not contain a root dictionary."
            || (message.hasPrefix("Missing ") && message.hasSuffix(" in torrent metainfo.")))
    }

    public func isMissingGID(_ gid: String) -> Bool { code == 1 && message == "GID \(gid) is not found" }
}

private struct Aria2Reply<Result: Decodable>: Decodable {
    let result: Result?
    let error: Aria2RPCError?
}

private final class LocalRPC: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

public struct Aria2Client: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let endpoint: URL?
    private let secret: String
    private let send: Transport

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        return URLSession(configuration: config, delegate: LocalRPC(), delegateQueue: nil)
    }()

    public init(port: Int, secret: String) {
        self.init(port: port, secret: secret) { try await Self.session.data(for: $0) }
    }

    init(port: Int, secret: String, send: @escaping Transport) {
        self.endpoint = URL(string: "http://127.0.0.1:\(port)/jsonrpc")
        self.secret = secret
        self.send = send
    }

    public func version() async throws -> String {
        struct Version: Decodable { let version: String }
        let result: Version = try await call("getVersion", [])
        return result.version
    }

    /// HTTP 自定义头按 aria2 的语义转发；App 对浏览器凭据使用限定来源的描述文件请求。
    public func addURI(_ url: URL, directory: URL, headers: [String: String] = [:], gid: String? = nil) async throws -> String {
        var options: [String: Any] = ["dir": directory.path]
        options["gid"] = gid
        guard let scheme = url.scheme else { throw URLError(.unsupportedURL) }
        // URL scheme 不区分大小写，aria2 的磁力解析器只接受字面的小写 magnet:。
        let uri = scheme.lowercased() + url.absoluteString.dropFirst(scheme.count)
        if scheme.lowercased() == "magnet" {
            options["bt-save-metadata"] = "true"
            options["bt-load-saved-metadata"] = "true"
        } else {
            guard Naming.isWebURL(url), url.host?.isEmpty == false else { throw URLError(.unsupportedURL) }
            options["out"] = "source.torrent"
            options["follow-torrent"] = "false"
            options["follow-metalink"] = "false"
            options["auto-file-renaming"] = "false"
            options["allow-overwrite"] = "true"
            if !headers.isEmpty { options["header"] = headers.map { "\($0.key): \($0.value)" } }
        }
        return try await call("addUri", [[uri], options])
    }

    public func addTorrent(_ data: Data, directory: URL, gid: String? = nil) async throws -> String {
        guard data.count <= BitTorrent.maxMetadataSize else { throw CocoaError(.fileReadTooLarge) }
        var options = ["dir": directory.path]
        options["gid"] = gid
        return try await call("addTorrent", [data.base64EncodedString(), [String](), options])
    }

    public func tellStatus(_ gid: String) async throws -> Aria2Status {
        var result = try await currentStatus(gid)
        // 上千文件的种子也按普通任务的频率刷进度，只在准备交付时传一次文件清单。
        if result.status == .complete, result.isPayload {
            result.files = try await call("getFiles", [result.gid])
        }
        return result
    }

    private func currentStatus(_ gid: String) async throws -> Aria2Status {
        let keys = ["gid", "status", "totalLength", "completedLength", "downloadSpeed", "errorMessage", "errorCode",
                    "followedBy", "bittorrent", "connections", "verifiedLength", "verifyIntegrityPending"]
        var result: Aria2Status = try await call("tellStatus", [gid, keys])
        while let child = result.followedBy?.first {
            result = try await call("tellStatus", [child, keys])
        }
        return result
    }

    public func pause(_ gid: String) async throws { try await control("pause", gid) }
    public func unpause(_ gid: String) async throws { try await control("unpause", gid) }
    public func remove(_ gid: String) async throws { try await control("forceRemove", gid) }

    private func control(_ method: String, _ gid: String) async throws {
        do {
            let _: String = try await call(method, [gid])
        } catch let error as Aria2RPCError {
            // 用户点击到请求抵达之间，元数据可能恰好完成，操作要落在新 gid 上。
            let latest = try await currentStatus(gid)
            if method == "forceRemove", [.complete, .removed, .error].contains(latest.status) { return }
            guard latest.gid != gid else { throw error }
            let _: String = try await call(method, [latest.gid])
        }
    }

    private func call<Result: Decodable>(_ method: String, _ parameters: [Any]) async throws -> Result {
        guard let endpoint else { throw URLError(.badURL) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": UUID().uuidString, "method": "aria2." + method,
            "params": ["token:" + secret] + parameters,
        ], options: .withoutEscapingSlashes)
        let (data, response) = try await send(request)
        guard let http = response as? HTTPURLResponse else { throw EngineError.invalidResponse }
        let reply = try? JSONDecoder().decode(Aria2Reply<Result>.self, from: data)
        // aria2 有时用 HTTP 400 返回带原因的 JSON-RPC 错误。
        if let error = reply?.error { throw error }
        guard (200..<300).contains(http.statusCode) else { throw EngineError.status(http.statusCode) }
        guard let result = reply?.result else { throw EngineError.invalidResponse }
        return result
    }
}
