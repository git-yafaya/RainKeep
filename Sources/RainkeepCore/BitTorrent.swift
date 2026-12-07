import Darwin
import Foundation

public extension Naming {
    static func parseDownloadLinks(_ text: String) -> [URL] {
        text.split(whereSeparator: \.isWhitespace).compactMap { URL(string: String($0)) }
            .filter { isWebURL($0) || $0.scheme?.lowercased() == "magnet" }
    }
}

public extension BTDownload {
    func removeStagingDirectory(for id: UUID) throws {
        let taskDirectory = stagingDirectory(for: id)
        let parent = taskDirectory.deletingLastPathComponent().path
        // 从真实的暂存目录删除任务，避免沿同名符号链接清理到别处的文件。
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR || code == ELOOP { return }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        defer { close(fd) }
        if removefileat(fd, taskDirectory.lastPathComponent, nil, UInt32(REMOVEFILE_RECURSIVE)) != 0 {
            let code = errno
            if code != ENOENT { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }

        // rmdir 在同一次操作中检查并删除空目录；其他任务或用户文件仍在时会保留父目录。
        if rmdir(parent) != 0 {
            let code = errno
            guard code != ENOTEMPTY, code != EEXIST, code != ENOENT, code != ENOTDIR else { return }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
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
