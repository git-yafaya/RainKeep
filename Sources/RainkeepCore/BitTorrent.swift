import Darwin
import Foundation

public extension Naming {
    static func parseDownloadLinks(_ text: String) -> [URL] {
        text.split(whereSeparator: \.isWhitespace).compactMap { URL(string: String($0)) }
            .filter { isWebURL($0) || $0.scheme?.lowercased() == "magnet" }
    }
}

public extension BTDownload {
    static func torrentDirectoryPath(for id: UUID) -> String { "Torrents/\(id.uuidString)" }

    /// 只传任务 ID 时仅移除空目录；返回 false 表示仍有内容。
    @discardableResult
    func removeStagingDirectory(for id: UUID, source: URL? = nil, stateDirectory: URL? = nil,
                                helper: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/aria2c")) throws -> Bool {
        let parent = stagingDirectory(for: id).deletingLastPathComponent().path
        guard let fd = try Self.openDirectory(AT_FDCWD, parent) else {
            // 外置卷离线时看不到暂存目录，不能当作未完成任务的断点已经清空。
            if stateDirectory != nil {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: stagingRoot.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else {
                    throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: stagingRoot.path])
                }
            }
            return true
        }
        defer { close(fd) }
        let name = id.uuidString
        let cleanup = Result {
            let cache = BitTorrent.cachedTorrentName(source)
            guard cache != nil || stateDirectory != nil else { return }
            guard (try? Self.pruneDirectory(fd, name)) != true, let task = try Self.openDirectory(fd, name) else { return }
            defer { close(task) }
            let flags = O_NONBLOCK | O_NOFOLLOW_ANY
            let seed: Int32?
            if let cache {
                seed = try Self.openEntry(task, cache, flags: flags)
            } else if let stateDirectory, let base = try Self.openDirectory(AT_FDCWD, stateDirectory.path) {
                defer { close(base) }
                // 系统路径可能经过 /var；从状态目录开始，种子路径的每一级都禁止跟随符号链接。
                let receipt = Self.torrentDirectoryPath(for: id) + "/source.torrent"
                seed = try Self.openEntry(base, receipt, flags: flags)
            } else { return }
            guard let seed else { return }
            let handle = FileHandle(fileDescriptor: seed, closeOnDealloc: true)
            let paths = try BitTorrent.memberPaths(in: handle, helper: helper, expectedCache: cache)
            if stateDirectory != nil {
                for path in paths { try Self.removeFile(task, path[...]) }
            }
            if let cache { try Self.removeFile(task, [cache]) }
        }
        // 即使处理文件时出错，也单独检查两级目录是否已空。
        let pruned = try Self.pruneDirectory(fd, name)
        _ = try Self.pruneDirectory(AT_FDCWD, parent)
        try cleanup.get()
        return pruned
    }

    private static func openDirectory(_ fd: Int32, _ name: String) throws -> Int32? {
        try openEntry(fd, name, flags: O_DIRECTORY | O_NOFOLLOW)
    }

    private static func openEntry(_ fd: Int32, _ name: String, flags: Int32) throws -> Int32? {
        let entry = openat(fd, name, O_RDONLY | O_CLOEXEC | flags)
        if entry >= 0 { return entry }
        let code = errno
        if code == ENOENT || code == ENOTDIR || code == ELOOP { return nil }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    /// 非空时保留目录；目录替换成文件或链接时也不碰。
    private static func pruneDirectory(_ fd: Int32, _ name: String) throws -> Bool {
        if unlinkat(fd, name, AT_REMOVEDIR) == 0 { return true }
        let code = errno
        switch code {
        case ENOENT, ENOTDIR, ELOOP: return true
        case ENOTEMPTY, EEXIST: return false
        default: throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    private static func removeFile(_ fd: Int32, _ path: ArraySlice<String>) throws {
        guard let name = path.first else { return }
        if path.count > 1 {
            guard let child = try openDirectory(fd, name) else { return }
            defer { close(child) }
            try removeFile(child, path.dropFirst())
            _ = try pruneDirectory(fd, name)
        } else {
            var info = stat()
            if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                let code = errno
                if code == ENOENT || code == ENAMETOOLONG { return }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            if info.st_mode & S_IFMT == S_IFREG, unlinkat(fd, name, 0) != 0 && errno != ENOENT {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }
}

public enum BitTorrent {
    public static let rpcMaxRequestSize = 128 * 1024 * 1024
    // Base64 每 3 字节占 4 字节，额外留 16 KiB 给 JSON、口令和暂存路径。
    static let maxMetadataSize = (rpcMaxRequestSize - 16 * 1024) / 4 * 3

    public static func metadata(at file: URL) throws -> Data {
        guard file.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let resolved = file.resolvingSymlinksInPath()
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= maxMetadataSize else { throw CocoaError(.fileReadTooLarge) }
        let data = try Data(contentsOf: resolved, options: .mappedIfSafe)
        guard data.count <= maxMetadataSize else { throw CocoaError(.fileReadTooLarge) }
        return data
    }

    /// 浏览器可能只在文件名里给出 .torrent，网址本身是一个没有扩展名的接口。
    public static func accepts(_ url: URL, filename: String? = nil) -> Bool {
        if url.scheme?.lowercased() == "magnet" { return true }
        let torrentPath = url.path(percentEncoded: false).lowercased().hasSuffix(".torrent")
        if url.isFileURL {
            let host = url.host?.lowercased() ?? ""
            return torrentPath && (host.isEmpty || host == "localhost")
        }
        guard Naming.isWebURL(url), url.host?.isEmpty == false else { return false }
        return torrentPath || filename?.lowercased().hasSuffix(".torrent") == true
    }

    public static func magnetName(_ url: URL) -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? []
        var hash: String?
        for item in items {
            guard let value = item.value?.replacingOccurrences(of: "+", with: " ").removingPercentEncoding else { continue }
            switch item.name.lowercased() {
            case "dn":
                if let name = safeName(value) { return name }
            case "xt" where value.lowercased().hasPrefix("urn:btih:"):
                let digest = value.dropFirst("urn:btih:".count)
                if digest.count >= 8, digest.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    hash = String(digest.prefix(8))
                }
            default: continue
            }
        }
        return hash ?? "magnet"
    }

    /// 让同一版本的 aria2 给出实际落盘名；多文件种子只删除清单内的叶子。
    fileprivate static func memberPaths(in torrent: FileHandle, helper: URL, expectedCache: String?) throws -> [[String]] {
        var info = stat()
        guard fstat(torrent.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= maxMetadataSize else { throw CocoaError(.fileReadCorruptFile) }
        let process = Process(), output = Pipe()
        process.executableURL = helper
        process.arguments = ["--no-conf", "--no-netrc", "--show-files", "--torrent-file=/dev/stdin"]
        process.standardInput = torrent
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8),
              let header = text.range(of: "\nFiles:\nidx|path/length\n", options: .backwards) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let prefix = text[..<header.lowerBound]
        guard let line = prefix.split(separator: "\n").last, line.hasPrefix("Magnet URI: "),
              let magnet = URL(string: String(line.dropFirst("Magnet URI: ".count))),
              expectedCache == nil || cachedTorrentName(magnet) == expectedCache else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var paths: [[String]] = []
        for row in text[header.upperBound...].split(separator: "\n") {
            guard let split = row.firstIndex(of: "|"),
                  let index = Int(row[..<split].trimmingCharacters(in: .whitespaces)) else { continue }
            let file = row[row.index(after: split)...].utf8
            let path = file.dropFirst(2).split(separator: 0x2F, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            guard index == paths.count + 1, file.starts(with: [0x2E, 0x2F]), !path.isEmpty,
                  path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) }), paths.first?.first == nil || path.first == paths.first?.first
            else { throw CocoaError(.fileReadCorruptFile) }
            paths.append(path)
        }
        // 无 name 的种子会用输入文件名兜底，stdin.file 可能与下载时的实际名字不同。
        guard let root = paths.first?.first, root != "stdin.file" else { return [] }
        if let name = URLComponents(url: magnet, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "dn" })?.value {
            var base = name.utf8.split(separator: 0x2F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            if !base.isEmpty, paths.allSatisfy({ $0.starts(with: base) }) {
                base[base.count - 1] += ".aria2"
                paths.append(base)
            }
        }
        return paths
    }

    fileprivate static func cachedTorrentName(_ source: URL?) -> String? {
        guard let source, source.scheme?.lowercased() == "magnet" else { return nil }
        for item in URLComponents(url: source, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? [] {
            guard item.name == "xt", let value = item.value?.removingPercentEncoding, value.hasPrefix("urn:btih:") else { continue }
            let hash = value.dropFirst("urn:btih:".count)
            if hash.utf8.count == 40, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) { return hash.lowercased() + ".torrent" }
            // aria2 接受 Base32 的 info hash，但写入缓存时一律使用十六进制。
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
            if hash.utf8.count == 32, hash.allSatisfy(\.isASCII) {
                var bits = 0, buffer: UInt16 = 0
                var bytes: [UInt8] = []
                for letter in hash.uppercased().utf8 {
                    guard let value = alphabet.firstIndex(of: letter) else { break }
                    buffer = buffer << 5 | UInt16(value)
                    bits += 5
                    if bits >= 8 {
                        bits -= 8
                        bytes.append(UInt8(truncatingIfNeeded: buffer >> bits))
                    }
                }
                if bytes.count == 20 { return bytes.map { String(format: "%02x", $0) }.joined() + ".torrent" }
            }
        }
        return nil
    }

    static func safeName(_ name: String?) -> String? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }

    /// aria2 会把 --header 带到重定向目标；浏览器的身份凭据和来源页只能交给原站。
    public static func requiresScopedHeaders(_ headers: [String: String]) -> Bool {
        headers.keys.contains { $0.caseInsensitiveCompare("User-Agent") != .orderedSame }
    }

    public static func downloadMetadata(_ url: URL, to destination: URL, headers: [String: String]) async throws {
        let redirect = TorrentRedirect(source: url, headers: headers)
        guard let request = redirect.request(to: url) else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (temporary, response) = try await session.download(for: request, delegate: redirect)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse else { throw EngineError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw EngineError.status(http.statusCode) }
        try Task.checkCancellation()
        // 临时下载文件可能位于另一卷，原子写确保重启时看到的一定是完整种子。
        try metadata(at: temporary).write(to: destination, options: .atomic)
    }
}

final class TorrentRedirect: NSObject, URLSessionTaskDelegate {
    let source: URL
    let headers: [String: String]

    init(source: URL, headers: [String: String]) {
        self.source = source
        self.headers = headers
    }

    func request(to url: URL) -> URLRequest? {
        guard Naming.isWebURL(url), url.host?.isEmpty == false else { return nil }
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        let origin = url.scheme?.lowercased() == source.scheme?.lowercased()
            && url.host?.lowercased() == source.host?.lowercased() && port(url) == port(source)
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        for (key, value) in headers where origin || key.caseInsensitiveCompare("User-Agent") == .orderedSame {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url.flatMap { self.request(to: $0) }
    }
}
