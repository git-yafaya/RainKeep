// 验证下载目录扫描和浏览器另选保存位置的校验
import Foundation
import Testing
@testable import RainkeepCore

@Test func scanListsCategoryFoldersAndFiles() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = FileManager.default
    for dir in ["视频/旧", "游戏/存档/一/二", "App.app/Contents"] {
        try files.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
    }
    for file in ["a.zip", "b.zip.part", "b.zip.part.json", "c.crdownload", ".DS_Store",
                 "视频/m.mp4", "视频/旧/x.mp4", "游戏/s.json", "游戏/存档/一/二/deep.txt"] {
        try Data("1".utf8).write(to: root.appending(path: file))
    }
    let scan = try #require(FolderScan(root: root, maxDepth: 3, typeFolders: ["视频"]))
    #expect(scan.folders.map(\.path) == [["游戏"], ["游戏", "存档"], ["游戏", "存档", "一"]])
    let listed = scan.files.map { ($0.folder, $0.url.lastPathComponent) }
    #expect(listed.map(\.1) == ["App.app", "a.zip", "s.json", "m.mp4"])
    #expect(listed.map(\.0) == [[], [], ["游戏"], []])
    #expect(scan.files.allSatisfy { $0.inode != 0 })
    #expect(FolderScan(root: root.appending(path: "nope"), maxDepth: 3, typeFolders: []) == nil)
}

@Test func onlySafeFoldersFromBrowser() {
    let home = URL(fileURLWithPath: "/Users/me")
    #expect(Naming.isSafeSaveFolder("/Users/me/Desktop", home: home))
    #expect(Naming.isSafeSaveFolder("/Users/me/Documents/资料", home: home))
    #expect(Naming.isSafeSaveFolder("/Volumes/盘/下载", home: home))
    for path in ["/Users/me", "/Users/me/", "/Users/me/Library/LaunchAgents", "/Users/me/.ssh", "/Users/me/a/.git/hooks",
                 "/Users/me/../other/Desktop", "/Users/other/Desktop", "/etc", "/Volumes", "Desktop"] {
        #expect(!Naming.isSafeSaveFolder(path, home: home), "\(path)")
    }
}

/// 老版本存的分类和任务没有 inode，读进来是 nil；新存的 inode 能原样读回
@Test func inodeIsOptionalInSavedState() throws {
    let old = #"{"id":"11111111-1111-1111-1111-111111111111","name":"旧"}"#
    #expect(try JSONDecoder().decode(UserCategory.self, from: Data(old.utf8)).inode == nil)
    var tree = CategoryTree()
    let added = tree.add("新", parent: nil)
    let category = try #require(added)
    tree.setInode(42, of: category.id)
    var item = DownloadItem(name: "a.zip", size: 1)
    item.inode = 7
    let decodedTree = try JSONDecoder().decode(CategoryTree.self, from: JSONEncoder().encode(tree))
    #expect(decodedTree[category.id]?.inode == 42)
    #expect(try JSONDecoder().decode(DownloadItem.self, from: JSONEncoder().encode(item)).inode == 7)
}

@Test func scanKeepsRenamedTorrentFolderTogetherAndIgnoresStaging() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    for name in [".rainkeep-bt/job/album/disc", "work/album.png/disc", "Other"] {
        try files.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
    }
    try Data([1]).write(to: root.appending(path: ".rainkeep-bt/job/album.aria2"))
    try Data([1]).write(to: root.appending(path: "work/album.png/disc/song"))
    let album = root.appending(path: "work/album.png")
    let inode = FolderScan.inode(of: album)
    for name in ["work/album.png", "Other/renamed.part"] {
        let target = root.appending(path: name)
        if name.hasPrefix("Other/") { try files.moveItem(at: album, to: target) }
        let scan = try #require(FolderScan(root: root, maxDepth: 3, typeFolders: ["Other"], taskDirectories: [inode]))
        #expect(scan.folders.map(\.path) == [["work"]])
        #expect(scan.files.map { $0.url.resolvingSymlinksInPath().path } == [target.resolvingSymlinksInPath().path])
        #expect(scan.files[0].folder == (name.hasPrefix("Other/") ? [] : ["work"]))
    }
}
