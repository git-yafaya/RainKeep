// 只使用临时目录和独立存盘，不启动主窗口、网络监听或真实的下载任务。
import Foundation
import Testing
@testable import Rainkeep
@testable import RainkeepCore

@MainActor
struct DownloadStoreTests {
    private let files = FileManager.default
    private let source = URL(string: "https://example.invalid/book.txt")!

    private func withStore(_ run: (DownloadStore, URL) throws -> Void) throws {
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        let state = root.appending(path: "state.json")
        var settings = AppSettings()
        settings.notify = false
        settings.classify = false
        settings.downloadDir = root.appending(path: "downloads", directoryHint: .isDirectory)
        try files.createDirectory(at: settings.downloadDir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try SavedState(items: [], settings: settings, categories: nil, learner: nil).encoded().write(to: state)
        try run(DownloadStore(stateFile: state), settings.downloadDir)
    }

    @Test func cancellingNewCategoryPreservesOrdinaryFile() throws {
        try withStore { store, root in
            let original = root.appending(path: store.language.pick("未命名分类", "Untitled Category"))
            try Data([1]).write(to: original)
            store.newCategory(parent: nil)
            let draft = try #require(store.justCreated)
            #expect(store.folder(of: draft).path != original.path)
            store.cancelRename(draft)
            #expect(try Data(contentsOf: original) == Data([1]))
        }
    }

    @Test func deletingCategoryWithOnlyHiddenFilesSurvivesRescan() throws {
        try withStore { store, root in
            let folder = root.appending(path: "Project")
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            for name in [".DS_Store", "._book.txt", ".localized", ".notes"] {
                try Data([2]).write(to: folder.appending(path: name))
            }
            try Data([3]).write(to: folder.appending(path: "book.txt"))
            store.syncWithFolder()
            let category = try #require(store.categories.items.first)
            store.deleteCategory(category.id)
            store.syncWithFolder()
            #expect(!files.fileExists(atPath: folder.path))
            #expect(store.categories.items.isEmpty)
            #expect(try Data(contentsOf: root.appending(path: "book.txt")) == Data([3]))
        }
    }

    @Test(arguments: ["普通文件", "子目录", "符号链接"])
    func deletingCategoryPreservesNonemptyFolder(_ kind: String) throws {
        try withStore { store, root in
            let folder = root.appending(path: "Project")
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            let hidden = folder.appending(path: ".localized")
            try Data([2]).write(to: hidden)
            store.syncWithFolder()
            let category = try #require(store.categories.items.first)
            // 上次扫描后才出现的文件不在可迁移的任务中，清理分类时必须保留。
            let file = folder.appending(path: "keep.txt")
            let child = folder.appending(path: ".child")
            let link = folder.appending(path: ".link")
            switch kind {
            case "普通文件": try Data([4]).write(to: file)
            case "子目录": try files.createDirectory(at: child, withIntermediateDirectories: false)
            default: try files.createSymbolicLink(at: link, withDestinationURL: hidden)
            }
            store.deleteCategory(category.id)
            #expect(try Data(contentsOf: hidden) == Data([2]))
            switch kind {
            case "普通文件": #expect(try Data(contentsOf: file) == Data([4]))
            case "子目录": #expect(files.fileExists(atPath: child.path))
            default: #expect(try files.destinationOfSymbolicLink(atPath: link.path) == hidden.path)
            }
        }
    }

    @Test(arguments: ["book.txt.part", "book.txt.PART.JSON"])
    func finalAndPartialNamesNeverOverlap(_ name: String) throws {
        for names in [[name, "book.txt"], ["book.txt", name]] {
            try withStore { store, root in
                store.add(urls: names.map { source.deletingLastPathComponent().appending(path: $0) })
                store.pauseOrResumeAll()
                let reserved = store.items.flatMap { item in
                    [item.name, item.name + ".part", item.name + ".part.json"].map { $0.lowercased() }
                }
                #expect(Set(reserved).count == 6)
                let task = try #require(store.items.first)
                let target = try #require(task.destination)
                let source = try #require(task.url)
                try Data([10]).write(to: target.appendingPathExtension("part"))
                #expect(store.httpDestination(target, for: task.id, source: source) != target)
            }
        }
    }

    @Test(arguments: ["损坏", "缺失", "链接不符", "旧记录"])
    func restartsOwnPartialAtOriginalName(_ kind: String) throws {
        try withStore { store, root in
            let dest = root.appending(path: "book.txt")
            let part = dest.appendingPathExtension("part")
            let manifest = part.appendingPathExtension("json")
            let response = try #require(HTTPURLResponse(url: source, statusCode: 200, httpVersion: nil,
                                                       headerFields: ["Content-Length": "4", "ETag": "\"v1\""]))
            let job = DownloadJob(url: source, destination: dest)
            let resource = EngineResource(source, response)
            let file = try EngineFile(job, resource: resource, ranged: true) { _ in }
            _ = try file.write(Data([1, 2]), to: 0, requestedEnd: 4)
            try file.checkpoint()
            var task = DownloadItem(name: "book.txt", url: source, destination: dest, size: 4, received: 2, status: .paused)
            if kind != "旧记录" { task.partialFileID = file.partialFileID }
            store.items = [task]
            store.save()
            switch kind {
            case "缺失": try files.removeItem(at: manifest)
            case "损坏", "旧记录": try Data("{".utf8).write(to: manifest)
            default:
                let other = source.appending(path: "other")
                let data = try Data(contentsOf: manifest)
                var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                var metadata = try #require(json["resource"] as? [String: Any])
                metadata["url"] = other.absoluteString
                json["resource"] = metadata
                try JSONSerialization.data(withJSONObject: json).write(to: manifest)
            }
            let restored = DownloadStore(stateFile: store.stateFile)
            let target = restored.httpDestination(dest, for: task.id, source: source)
            #expect(target == dest)
            #expect(!files.fileExists(atPath: part.path))
            #expect(!files.fileExists(atPath: manifest.path))
            let restarted = try EngineFile(job, resource: resource, ranged: true) { _ in }
            #expect(restarted.claimRange(active: [])?.range == 0..<4)
            _ = try restarted.write(Data([3, 4, 5, 6]), to: 0, requestedEnd: 4)
            _ = try restarted.finish(at: target)
            #expect(try Data(contentsOf: dest) == Data([3, 4, 5, 6]))
        }
    }

    @Test(arguments: ["排队期间出现", "其他任务占用", "原文件被替换", "其他任务占用临时文件"])
    func foreignPartialIsPreserved(_ kind: String) throws {
        try withStore { store, root in
            let dest = root.appending(path: "book.txt")
            let part = dest.appendingPathExtension("part")
            let manifest = part.appendingPathExtension("json")
            var task = DownloadItem(name: "book.txt", url: source, destination: dest, size: 0)
            if kind != "排队期间出现" {
                try Data([1, 2]).write(to: part)
                task.partialFileID = try #require(PartialFileID(at: part))
                task.received = 2
                task.status = .paused
                if kind == "原文件被替换" {
                    try files.moveItem(at: part, to: root.appending(path: "other"))
                } else {
                    let occupied = kind == "其他任务占用" ? dest : part
                    store.items.append(DownloadItem(name: occupied.lastPathComponent, url: source, destination: occupied, size: 2))
                }
            }
            store.items.append(task)
            try Data([7, 8]).write(to: part)
            try Data([9]).write(to: manifest)
            let target = store.httpDestination(dest, for: task.id, source: source)
            #expect(target.lastPathComponent == "book (1).txt")
            #expect(try Data(contentsOf: part) == Data([7, 8]))
            #expect(try Data(contentsOf: manifest) == Data([9]))
        }
    }

    @Test func newCategorySurvivesFirstScan() throws {
        try withStore { store, root in
            store.newCategory(parent: nil)
            let id = try #require(store.justCreated)
            store.rename(id, to: "Videos")
            store.syncWithFolder()
            let current = try #require(store.categories[id])
            #expect(current.name != "Videos")
            store.rename(id, to: ".hidden")
            store.syncWithFolder()
            #expect(store.categories[id]?.name == current.name)
            #expect(files.fileExists(atPath: root.appending(path: current.name).path))
        }
    }

    @Test func movedFileKeepsIdentityWhenAnEarlierNameMatches() throws {
        try withStore { store, root in
            let old = root.appending(path: "book.txt")
            try Data([1]).write(to: old)
            let item = DownloadItem(name: "book.txt", url: source, destination: old, size: 1, received: 1, status: .completed)
            store.items = [item]
            store.syncWithFolder()
            for name in ["A", "Z"] {
                try files.createDirectory(at: root.appending(path: name), withIntermediateDirectories: false)
            }
            let actual = root.appending(path: "Z/book.txt")
            try files.moveItem(at: old, to: actual)
            try Data([2]).write(to: root.appending(path: "A/book.txt"))
            store.syncWithFolder()
            #expect(store.items.first { $0.id == item.id }?.destination?.standardizedFileURL.path == actual.standardizedFileURL.path)
            #expect(store.items.count == 2)
        }
    }

    @Test func pausedTaskFollowsFolderAndRemembersManualUngrouping() throws {
        try withStore { store, root in
            let old = root.appending(path: "A")
            let new = root.appending(path: "B")
            try files.createDirectory(at: old, withIntermediateDirectories: false)
            store.syncWithFolder()
            let category = try #require(store.categories.items.first)
            let dest = old.appending(path: "book.txt")
            var task = DownloadItem(name: "book.txt", url: source, destination: dest, size: 4, status: .paused)
            task.group = category.id
            task.autoSorted = true
            store.items = [task]
            let response = try #require(HTTPURLResponse(url: source, statusCode: 200, httpVersion: nil,
                                                       headerFields: ["Content-Length": "4", "ETag": "\"v1\""]))
            let engine = try EngineFile(DownloadJob(url: source, destination: dest),
                                        resource: EngineResource(source, response), ranged: true) { _ in }
            _ = try engine.write(Data([1, 2]), to: 0, requestedEnd: 4)
            try engine.checkpoint()
            try files.moveItem(at: old, to: new)
            try files.createDirectory(at: old, withIntermediateDirectories: false)
            store.syncWithFolder()
            let moved = new.appending(path: "book.txt")
            #expect(store.items.first?.destination?.path == moved.path)
            #expect(DownloadEngine.hasCheckpoint(for: source, at: moved))
            store.assign(task.id, to: nil)
            let restored = DownloadStore(stateFile: store.stateFile)
            try Data([1, 2, 3, 4]).write(to: moved)
            restored.finish(task.id)
            restored.syncWithFolder()
            #expect(restored.items.first?.destination?.path == root.appending(path: "book.txt").path)
            #expect(restored.items.first?.group == nil)
            #expect(restored.items.first?.ungroupOnCompletion == nil)
        }
    }
}
