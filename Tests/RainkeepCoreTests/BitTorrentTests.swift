import Foundation
import Testing
@testable import RainkeepCore

@Test func addDialogParsesMagnetAndWebLinksInPasteOrder() {
    let magnet = "MAGNET:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=a%2Bb+c"
    let http = "http://example.org/a"
    let https = "https://example.org/b.torrent?key=1"
    #expect(Naming.parseDownloadLinks(magnet).map(\.absoluteString) == [magnet])
    let text = "\(https)\r\n\(magnet)\n\t\(http) \(magnet)"
    #expect(Naming.parseDownloadLinks(text).map(\.absoluteString) == [https, magnet, http, magnet])
    #expect(Naming.parseDownloadLinks("text file:///tmp/a.torrent ftp://example.org/a \(http)").map(\.absoluteString) == [http])
}

@Test func btCleanupRemovesOnlyAnEmptyStagingParent() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let bt = BTDownload(stagingRoot: root, chosenFolder: nil)
    let first = UUID(), second = UUID()
    let firstDir = bt.stagingDirectory(for: first), secondDir = bt.stagingDirectory(for: second)
    let parent = firstDir.deletingLastPathComponent()
    try fm.createDirectory(at: firstDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: secondDir, withIntermediateDirectories: true)
    try bt.removeStagingDirectory(for: first)
    #expect(!fm.fileExists(atPath: firstDir.path))
    #expect(fm.fileExists(atPath: secondDir.path))

    let userFile = parent.appending(path: ".keep")
    try Data([9]).write(to: userFile)
    try bt.removeStagingDirectory(for: second)
    #expect(try Data(contentsOf: userFile) == Data([9]))
    try fm.removeItem(at: userFile)
    try fm.createDirectory(at: secondDir, withIntermediateDirectories: true)
    try bt.removeStagingDirectory(for: second)
    #expect(!fm.fileExists(atPath: parent.path))
    #expect(fm.fileExists(atPath: root.path))
    try bt.removeStagingDirectory(for: second)
}

@Test func btCleanupDistinguishesOfflineRootFromMissingStagingDirectory() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    let volume = root.appending(path: "volume")
    let bt = BTDownload(stagingRoot: volume, chosenFolder: nil)
    let id = UUID()
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    #expect(throws: CocoaError.self) { try bt.removeStagingDirectory(for: id, stateDirectory: root) }
    try fm.createDirectory(at: volume, withIntermediateDirectories: false)
    #expect(try bt.removeStagingDirectory(for: id, stateDirectory: root))
}

@Test func btCleanupPreservesASymlinkedParentAndItsContents() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let bt = BTDownload(stagingRoot: root, chosenFolder: nil)
    let id = UUID()
    let parent = bt.stagingDirectory(for: id).deletingLastPathComponent()
    let other = root.appending(path: "backup")
    let backup = other.appending(path: id.uuidString)
    try fm.createDirectory(at: backup, withIntermediateDirectories: true)
    let userFile = backup.appending(path: "keep")
    try Data([9]).write(to: userFile)
    try fm.createSymbolicLink(at: parent, withDestinationURL: other)
    try bt.removeStagingDirectory(for: id)
    #expect(try fm.destinationOfSymbolicLink(atPath: parent.path) == other.path)
    #expect(try Data(contentsOf: userFile) == Data([9]))
}

@Test func btCleanupPrunesUnreadableEmptyTaskWithAnActiveSibling() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let bt = BTDownload(stagingRoot: root, chosenFolder: nil)
    let id = UUID(), task = bt.stagingDirectory(for: id)
    let sibling = bt.stagingDirectory(for: UUID())
    try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
    try fm.createDirectory(at: task, withIntermediateDirectories: false, attributes: [.posixPermissions: 0])
    let active = sibling.appending(path: "film.aria2")
    try Data([1]).write(to: active)
    defer { if fm.fileExists(atPath: task.path) { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: task.path) } }
    try bt.removeStagingDirectory(for: id)
    #expect(!fm.fileExists(atPath: task.path))
    #expect(try Data(contentsOf: active) == Data([1]))
}

private let cleanupHelper = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: ".build/Rainkeep.app/Contents/Helpers/aria2c")

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: cleanupHelper.path)), arguments: [false, true])
func btCleanupRemovesOnlyDeclaredFiles(_ magnet: Bool) throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let bt = BTDownload(stagingRoot: root, chosenFolder: nil)
    let id = UUID(), task = bt.stagingDirectory(for: id)
    let album = task.appending(path: "album")
    try fm.createDirectory(at: album, withIntermediateDirectories: true)
    let metadata = try #require(Data(base64Encoded: """
        ZDQ6aW5mb2Q1OmZpbGVzbGQ2Omxlbmd0aGkxZTQ6cGF0aGwzOm9uZWVlZDY6bGVuZ3RoaTFlNDpwYXRobDM6dHdvZWVl
        NDpuYW1lNTphbGJ1bTEyOnBpZWNlIGxlbmd0aGkxNjM4NGU2OnBpZWNlczIwOl+EWZgvn2GfSw2a8lQqIIblakvvNzpw
        cml2YXRlaTFlZWU=
        """, options: .ignoreUnknownCharacters))
    // 即使 TMPDIR 在仓库内，也覆盖 macOS 系统临时路径经过符号链接的情形。
    let alias = root.appending(path: "alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: root)
    let stateDirectory = alias.appending(path: "Rainkeep")
    let torrents = stateDirectory.appending(path: "Torrents")
    let receipt = torrents.appending(path: "\(id.uuidString)/source.torrent")
    try fm.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
    let cache = task.appending(path: "7dace87501155fb120f51cd74cf8b83d0dd6a84e.torrent")
    try metadata.write(to: magnet ? cache : receipt)
    let link = try #require(URL(string: "magnet:?xt=urn:btih:PWWOQ5IBCVP3CIHVDTLUZ6FYHUG5NKCO"))
    let control = task.appending(path: "album.aria2")
    let keep = album.appending(path: ".keep")
    let notes = task.appending(path: "notes/keep.txt")
    try fm.createDirectory(at: notes.deletingLastPathComponent(), withIntermediateDirectories: true)
    for file in [control, album.appending(path: "one"), album.appending(path: "two"), keep, notes, task.appending(path: "notes.aria2")] {
        try Data([7]).write(to: file)
    }
    try bt.removeStagingDirectory(for: id, source: magnet ? link : receipt, stateDirectory: stateDirectory, helper: cleanupHelper)
    #expect(try fm.contentsOfDirectory(atPath: album.path) == [".keep"])
    #expect(try Data(contentsOf: notes) == Data([7]))
    #expect(try Data(contentsOf: task.appending(path: "notes.aria2")) == Data([7]))
    #expect(!fm.fileExists(atPath: control.path) && !fm.fileExists(atPath: cache.path))

    // 把真实的负载目录移开并换成符号链接，清单中的两个名字此时都在链接目标中。
    try fm.removeItem(at: album)
    let outside = root.appending(path: "other")
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data([9]).write(to: outside.appending(path: "one"))
    try fm.createSymbolicLink(at: album, withDestinationURL: outside)
    try metadata.write(to: receipt)
    try bt.removeStagingDirectory(for: id, stateDirectory: stateDirectory, helper: cleanupHelper)
    #expect(try Data(contentsOf: outside.appending(path: "one")) == Data([9]))
    #expect(try fm.destinationOfSymbolicLink(atPath: album.path) == outside.path)

    if magnet {
        let foreign = Data("d4:infod6:lengthi1e4:name1:x12:piece lengthi16384e6:pieces20:00000000000000000000ee".utf8)
        try foreign.write(to: cache)
        #expect(throws: CocoaError.self) {
            try bt.removeStagingDirectory(for: id, source: link, helper: cleanupHelper)
        }
        #expect(try Data(contentsOf: cache) == foreign)
    } else {
        let moved = root.appending(path: "other-torrents")
        try fm.moveItem(at: torrents, to: moved)
        try fm.createSymbolicLink(at: torrents, withDestinationURL: moved)
        try Data([7]).write(to: control)
        try bt.removeStagingDirectory(for: id, stateDirectory: stateDirectory, helper: cleanupHelper)
        #expect(try Data(contentsOf: control) == Data([7]))
    }
}

@Test func btCleanupPreservesASymlinkInPlaceOfTheTaskDirectory() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let bt = BTDownload(stagingRoot: root, chosenFolder: nil)
    let id = UUID(), task = bt.stagingDirectory(for: id)
    try fm.createDirectory(at: task.deletingLastPathComponent(), withIntermediateDirectories: true)
    let outside = root.appending(path: "backup")
    try fm.createDirectory(at: outside, withIntermediateDirectories: false)
    let marker = outside.appending(path: "x.aria2")
    try Data([9]).write(to: marker)
    try fm.createSymbolicLink(at: task, withDestinationURL: outside)
    try bt.removeStagingDirectory(for: id)
    #expect(try fm.destinationOfSymbolicLink(atPath: task.path) == outside.path)
    #expect(try Data(contentsOf: marker) == Data([9]))
}

@Test func bitTorrentInputs() {
    #expect(BitTorrent.accepts(URL(string: "MAGNET:?xt=urn:btih:12345678")!))
    #expect(BitTorrent.accepts(URL(string: "https://example.org/a%20b.ToRrEnT?key=1")!))
    #expect(BitTorrent.accepts(URL(string: "https://example.org/123")!, filename: "拾雨.torrent"))
    #expect(BitTorrent.accepts(URL(fileURLWithPath: "/tmp/file.torrent")))
    #expect(!BitTorrent.accepts(URL(string: "https://example.org/file.zip?q=a.torrent")!))
    #expect(!BitTorrent.accepts(URL(string: "ftp://example.org/file.torrent")!))
    #expect(!BitTorrent.accepts(URL(string: "file://other-host/file.torrent")!))
    #expect(!BitTorrent.accepts(URL(fileURLWithPath: "/tmp/file.zip")))
}

@Test func bitTorrentMagnetNames() {
    let prefix = "magnet:?xt=urn:btih:ABCDEF0123456789"
    #expect(BitTorrent.magnetName(URL(string: prefix + "&dn=Part+1%20%2B+%E9%9B%A8")!) == "Part 1 + 雨")
    #expect(BitTorrent.magnetName(URL(string: prefix + "&dn=")!) == "ABCDEF01")
    for name in ["..", "..%2Foutside", "..%5Coutside", "%0Anote"] {
        #expect(BitTorrent.magnetName(URL(string: prefix + "&dn=" + name)!) == "ABCDEF01")
    }
    #expect(BitTorrent.magnetName(URL(string: "magnet:?xt=urn:btih:..%2Foutside")!) == "magnet")
}

@Test func bitTorrentCredentialsStayAtTheirOrigin() throws {
    let source = URL(string: "https://accounts.example.org/export")!
    let headers = ["Cookie": "session=example", "Referer": "https://accounts.example.org/private", "User-Agent": "test"]
    #expect(BitTorrent.requiresScopedHeaders(headers))
    #expect(!BitTorrent.requiresScopedHeaders(["User-Agent": "test"]))
    let redirect = TorrentRedirect(source: source, headers: headers)
    let same = try #require(redirect.request(to: URL(string: "https://accounts.example.org:443/next")!))
    #expect(same.value(forHTTPHeaderField: "Cookie") == headers["Cookie"])
    #expect(same.value(forHTTPHeaderField: "Referer") == headers["Referer"])
    for target in ["https://cdn.example.org/a", "http://accounts.example.org/a", "https://accounts.example.org:444/a"] {
        let other = try #require(redirect.request(to: URL(string: target)!))
        #expect(other.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(other.value(forHTTPHeaderField: "Referer") == nil)
        #expect(other.value(forHTTPHeaderField: "User-Agent") == "test")
    }
    #expect(redirect.request(to: URL(fileURLWithPath: "/tmp/file.torrent")) == nil)
}

@Test func bitTorrentMetadataAcceptsOnlyFilesThatFitTheRPCBody() async throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appending(path: UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }
    let file = directory.appending(path: "seed.torrent")
    let link = directory.appending(path: "link.torrent")
    let bytes = Data("small".utf8)
    try bytes.write(to: file)
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(try BitTorrent.metadata(at: link) == bytes)
    #expect(throws: CocoaError.self) { try BitTorrent.metadata(at: directory) }

    // 稀疏文件只占用几个字节磁盘，超过 JSON-RPC 限制时在读取和编码前报错。
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: UInt64(BitTorrent.maxMetadataSize + 1))
    try handle.close()
    let readError = #expect(throws: CocoaError.self) { try BitTorrent.metadata(at: file) }
    #expect(readError?.code == .fileReadTooLarge)
    let mapping = try Data(contentsOf: file, options: .alwaysMapped)
    let rpc = Aria2Client(port: 6800, secret: "unused") { _ in throw URLError(.cannotConnectToHost) }
    let sendError = await #expect(throws: CocoaError.self) { try await rpc.addTorrent(mapping, directory: directory) }
    #expect(sendError?.code == .fileReadTooLarge)
}
