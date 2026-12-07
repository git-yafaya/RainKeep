// 验证浏览器请求的往返编码和 URL scheme 的信任边界。
import Foundation
import Testing
import RainkeepCore

/// 查询串内的分隔符、Unicode 和可选字段均应原样保留。
@Test func browserRequestRoundTrip() throws {
    let link = try #require(URL(string: "https://example.org/a?q=a%2Bb&file=1#piece"))
    let request = try #require(BrowserRequest(url: link, referrer: "https://example.org/?a=1&b=2",
                                              filename: "资料 + 100% & #1.zip", directory: "/Users/me/项目 & 资料",
                                              cookies: "token=a+b/c==; id=42", userAgent: "Browser/123"))
    #expect(BrowserRequest.parse(try BrowserRequest.url(for: request)) == request)
    #expect(request.headers == ["Referer": "https://example.org/?a=1&b=2",
                                "Cookie": "token=a+b/c==; id=42", "User-Agent": "Browser/123"])
    let minimal = try #require(BrowserRequest(url: link))
    #expect(BrowserRequest.parse(try BrowserRequest.url(for: minimal)) == minimal)
    #expect(minimal.headers.isEmpty)
}

@Test func limitsEncodedBrowserURLBytes() throws {
    let link = try #require(URL(string: "https://example.org/download"))
    func request(_ filename: String) throws -> BrowserRequest {
        try #require(BrowserRequest(url: link, filename: filename))
    }
    let prefix = "雨"
    let size = try BrowserRequest.url(for: request(prefix)).absoluteString.utf8.count
    let name = prefix + String(repeating: "a", count: 64 * 1024 - size)
    let exact = try BrowserRequest.url(for: request(name))
    #expect(exact.absoluteString.utf8.count == 64 * 1024)
    let over = try request(name + "a")
    #expect(throws: URLError(.dataLengthExceedsMaximum)) { try BrowserRequest.url(for: over) }
    let expanded = try request(String(repeating: "雨", count: 8_000))
    #expect(throws: URLError(.dataLengthExceedsMaximum)) { try BrowserRequest.url(for: expanded) }
}

/// 外部调用者不能指定其他协议、歧义目标、危险文件名或多行请求头。
@Test(arguments: [
    "https://add?url=https://example.org", "rainkeep://other?url=https://example.org",
    "rainkeep://add?url=file:///tmp/file", "rainkeep://add?url=data:text/plain,abc",
    "rainkeep://add?url=blob:https://example.org/id", "rainkeep://add?url=https:///file",
    "rainkeep://add", "rainkeep://add?url=https://one.test&url=https://two.test",
    "rainkeep://add?url=https://example.org&cookies=a%0D%0AX-Header:1",
    "rainkeep://add?url=https://example.org&filename=..%2Foutside",
])
func rejectsInvalidBrowserRequests(_ raw: String) throws {
    let url = try #require(URL(string: raw))
    #expect(BrowserRequest.parse(url) == nil)
}

@Test func nestedMagnetPreservesQueryAndBrowserCannotImportLocalTorrent() throws {
    let magnet = try #require(URL(string: "magnet:?xt=urn:btih:12345678&dn=a%2Bb+c&tr=https%3A%2F%2Fexample.org"))
    let request = try #require(BrowserRequest(url: magnet, directory: "/Users/me/Downloads"))
    #expect(BrowserRequest.parse(try BrowserRequest.url(for: request)) == request)
    #expect(BrowserRequest(url: URL(fileURLWithPath: "/tmp/demo.torrent")) == nil)
    #expect(BrowserRequest(url: magnet, filename: "../elsewhere") == nil)
}
