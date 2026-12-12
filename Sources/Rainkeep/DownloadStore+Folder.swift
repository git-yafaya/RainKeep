// 下载目录和列表双向同步：文件夹就是分类，文件按所在文件夹归类，不是拾雨下的文件也列出来
import Foundation
import RainkeepCore

extension DownloadStore {
    /// 按类型建的文件夹两种语言都认，不当分类
    static let typeFolders = Set(FileCategory.allCases.flatMap { type in Language.allCases.map(type.name) })

    /// 启动时用存盘的 inode 认回拾雨没开时改过名的文件夹和文件；换下载位置时旧 inode 属于旧目录，不能用
    func watchDownloads(remembered: Bool = false) {
        folderIDs = remembered ? Dictionary(categories.items.compactMap { c in c.inode.map { ($0, c.id) } }) { first, _ in first } : [:]
        let root = settings.downloadDir.standardizedFileURL.pathComponents
        fileIDs = remembered ? Dictionary(items.compactMap { item -> (UInt64, UUID)? in
            guard let inode = item.inode, item.destination?.standardizedFileURL.pathComponents.starts(with: root) == true else { return nil }
            return (inode, item.id)
        }) { first, _ in first } : [:]
        watcher = FolderWatcher(settings.downloadDir) { [weak self] in self?.syncWithFolder() }
        syncWithFolder(initial: true)
    }

    func folder(of category: UUID) -> URL {
        categories.path(of: category).reduce(settings.downloadDir) { $0.appending(path: $1.name, directoryHint: .isDirectory) }
    }

    /// 文件还在下载目录里的任务跟着磁盘走，从列表移除会被下次扫描加回来，所以不给移除
    func isMirrored(_ item: DownloadItem) -> Bool { mirrored.contains(item.id) }

    /// initial：启动时扫到的外来文件当作旧文件排在列表最后，之后新出现的排最前
    func syncWithFolder(initial: Bool = false) {
        let root = settings.downloadDir.standardizedFileURL.pathComponents
        let directories = Set(items.compactMap { item -> UInt64? in
            guard item.status == .completed, item.bt?.isDirectory == true,
                  item.destination?.standardizedFileURL.pathComponents.starts(with: root) == true else { return nil }
            return item.inode
        })
        guard let scan = FolderScan(root: settings.downloadDir, maxDepth: CategoryTree.maxDepth,
                                    typeFolders: Self.typeFolders, taskDirectories: directories) else { return }
        var changed = false
        let groups = syncCategories(scan.folders, changed: &changed)
        syncFiles(scan.files, groups: groups, initial: initial, changed: &changed)
        if changed { save() }
    }

    /// 文件夹 → 分类：优先认回原目录，免得旧路径下新建的同名目录抢走原分类。
    /// 上次见过、这次不见了的文件夹当作在访达里删了；从没见过的（拾雨里新建的、老版本留下的分类）补建文件夹
    private func syncCategories(_ folders: [FolderScan.Folder], changed: inout Bool) -> [[String]: UUID] {
        var groups: [[String]: UUID] = [:]
        var seen: [UInt64: UUID] = [:]
        let previous = categories
        let reserved = Set(folders.compactMap { folderIDs[$0.inode] })
        var claimed = Set<UUID>()
        let pendingHTTP = items.contains { $0.status != .completed && $0.bt == nil }
        var moved: [String: URL] = [:]
        for folder in folders {
            let parent = folder.path.count > 1 ? groups[Array(folder.path.dropLast())] : nil
            guard folder.path.count == 1 || parent != nil, let name = folder.path.last else { continue }
            var id: UUID?
            if let known = folderIDs[folder.inode], let category = previous[known], !claimed.contains(known) {
                if category.parent != parent || category.name != name {
                    guard categories.move(known, to: parent, name: name) else { continue }
                    changed = true
                }
                id = known
                // 上级目录也可能同时被改名，比较整条旧路径和新路径。
                if pendingHTTP {
                    let old = previous.path(of: known).map(\.name)
                    if old != folder.path {
                        let from = settings.downloadDir.appending(path: old.joined(separator: "/"))
                        moved[from.standardizedFileURL.path] = settings.downloadDir.appending(path: folder.path.joined(separator: "/"))
                    }
                }
            } else {
                id = categories.children(of: parent).first {
                    $0.id != justCreated && !reserved.contains($0.id) && !claimed.contains($0.id)
                        && $0.name.caseInsensitiveCompare(name) == .orderedSame
                }?.id
            }
            if id == nil, let created = categories.add(name, parent: parent) {
                id = created.id
                changed = true
            }
            guard let id else { continue }  // 名字里有 : 这类不能当分类名的文件夹不管
            if categories[id]?.inode != folder.inode {
                categories.setInode(folder.inode, of: id)
                changed = true
            }
            groups[folder.path] = id
            claimed.insert(id)
            seen[folder.inode] = id
        }
        for category in categories.items where category.id != justCreated && !claimed.contains(category.id) && categories[category.id] != nil {
            if folderIDs.values.contains(category.id) {
                dropCategory(category.id)
                changed = true
                continue
            }
            do {
                try FileManager.default.createDirectory(at: folder(of: category.id), withIntermediateDirectories: true)
            } catch {
                showToast(language.pick("建分类文件夹失败：", "Couldn't create the category folder: ") + error.localizedDescription)
            }
        }
        if !moved.isEmpty { followMovedFolders(moved) }
        folderIDs = seen
        return groups
    }

    /// 断点随目录一起移动，不在成品扫描结果里。用实际下载路径匹配，任务的目标分类可能已手动改过。
    private func followMovedFolders(_ moved: [String: URL]) {
        for i in items.indices where items[i].status != .completed && items[i].bt == nil {
            guard let url = items[i].url, let old = items[i].destination,
                  let dir = moved[old.deletingLastPathComponent().standardizedFileURL.path] else { continue }
            let id = items[i].id
            let target = httpDestination(dir.appending(path: old.lastPathComponent), for: id, source: url)
            items[i].destination = target
            items[i].name = target.lastPathComponent
            // 保留旧任务句柄直到它自己退出，避免两次下载同时写同一份断点。
            jobs[id]?.cancel()
        }
    }

    /// 文件 → 任务：先为挪过位置的 inode 留好任务，再按路径匹配。旧记录没有 inode 时才按唯一的名字和大小认。
    /// 都认不出的是外来文件，建成已完成任务。外来文件从目录里消失就从列表去掉，拾雨下的保留（右键能重新下载）
    private func syncFiles(_ files: [FolderScan.File], groups: [[String]: UUID], initial: Bool, changed: inout Bool) {
        let files = files.filter { $0.folder.isEmpty || groups[$0.folder] != nil }
        let onDisk = Dictionary(files.map { ($0.url.standardizedFileURL.path, $0.inode) }) { first, _ in first }
        let inodes = Set(onDisk.values)
        var moved: [UInt64: Int] = [:]
        var byPath: [String: Int] = [:]
        var missing: [Int] = []
        for (i, item) in items.enumerated() {
            guard let path = item.destination?.standardizedFileURL.path else { continue }
            if item.status == .completed, let inode = item.inode, fileIDs[inode] == item.id,
               inodes.contains(inode), onDisk[path] != inode {
                moved[inode] = i
                continue
            }
            if byPath[path] == nil { byPath[path] = i }
            if item.status == .completed, item.inode == nil, onDisk[path] == nil,
               !FileManager.default.fileExists(atPath: path) { missing.append(i) }
        }
        var legacy: [URL: Int] = [:]
        if !missing.isEmpty {
            struct Key: Hashable { let name: String; let size: Int64 }
            let records = Dictionary(grouping: missing) { Key(name: items[$0].name, size: items[$0].size) }
            let unknown = files.filter { byPath[$0.url.standardizedFileURL.path] == nil && moved[$0.inode] == nil }
            for (key, matches) in Dictionary(grouping: unknown, by: { Key(name: $0.url.lastPathComponent, size: $0.size) }) {
                if matches.count == 1, let candidates = records[key], candidates.count == 1 {
                    legacy[matches[0].url] = candidates[0]
                }
            }
        }
        var tracked: Set<UUID> = []
        var seen: [UInt64: UUID] = [:]
        var added: [DownloadItem] = []
        for file in files {
            let group = file.folder.isEmpty ? nil : groups[file.folder]
            let index = moved[file.inode] ?? byPath[file.url.standardizedFileURL.path] ?? legacy[file.url]
            if let i = index, !tracked.contains(items[i].id) {
                tracked.insert(items[i].id)
                seen[file.inode] = items[i].id
                guard items[i].status == .completed else { continue }
                if items[i].inode != file.inode {
                    items[i].inode = file.inode
                    changed = true
                }
                if items[i].destination?.standardizedFileURL.path != file.url.standardizedFileURL.path {
                    items[i].destination = file.url.standardizedFileURL
                    items[i].name = file.url.lastPathComponent
                    changed = true
                }
                if items[i].group != group {
                    learnMove(i, to: group)  // 访达里挪进别的文件夹等于手动归类
                    items[i].group = group
                    items[i].autoSorted = false
                    changed = true
                }
                continue
            }
            var item = DownloadItem(name: file.url.lastPathComponent, destination: file.url.standardizedFileURL,
                                    size: file.size, received: file.size, status: .completed)
            item.group = group
            item.autoSorted = false
            item.inode = file.inode
            added.append(item)
            tracked.insert(item.id)
            seen[file.inode] = item.id
        }
        fileIDs = seen
        mirrored = tracked
        if items.contains(where: { $0.url == nil && $0.status == .completed && !tracked.contains($0.id) }) {
            items.removeAll { $0.url == nil && $0.status == .completed && !tracked.contains($0.id) }
            changed = true
        }
        guard !added.isEmpty else { return }
        if initial { items.insert(contentsOf: added, at: 0) } else { items.append(contentsOf: added) }
        changed = true
    }
}
