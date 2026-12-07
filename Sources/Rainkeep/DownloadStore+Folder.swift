// 下载目录和列表双向同步：文件夹就是分类，文件按所在文件夹归类，不是拾雨下的文件也列出来
import Foundation
import RainkeepCore

extension DownloadStore {
    /// 按类型建的文件夹两种语言都认，不当分类
    private static let typeFolders = Set(FileCategory.allCases.flatMap { type in Language.allCases.map(type.name) })

    /// 启动时用存盘的 inode 认回拾雨没开时改过名的文件夹和文件；换下载位置时旧 inode 属于旧目录，不能用
    func watchDownloads(remembered: Bool = false) {
        folderIDs = remembered ? Dictionary(categories.items.compactMap { c in c.inode.map { ($0, c.id) } }) { first, _ in first } : [:]
        fileIDs = remembered ? Dictionary(items.compactMap { item in item.inode.map { ($0, item.id) } }) { first, _ in first } : [:]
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

    /// 文件夹 → 分类：路径对得上直接用；访达里改名、挪动的按 inode 认回来；其余新文件夹建分类。
    /// 上次见过、这次不见了的文件夹当作在访达里删了；从没见过的（拾雨里新建的、老版本留下的分类）补建文件夹
    private func syncCategories(_ folders: [FolderScan.Folder], changed: inout Bool) -> [[String]: UUID] {
        var groups: [[String]: UUID] = [:]
        var seen: [UInt64: UUID] = [:]
        for folder in folders {
            let parent = folder.path.count > 1 ? groups[Array(folder.path.dropLast())] : nil
            guard folder.path.count == 1 || parent != nil, let name = folder.path.last else { continue }
            let claimed = Set(groups.values)
            var id = categories.children(of: parent).first {
                !claimed.contains($0.id) && $0.name.caseInsensitiveCompare(name) == .orderedSame
            }?.id
            if id == nil, let known = folderIDs[folder.inode], categories[known] != nil, !claimed.contains(known),
               categories.move(known, to: parent, name: name) {
                id = known
                changed = true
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
            seen[folder.inode] = id
        }
        let found = Set(groups.values)
        for category in categories.items where !found.contains(category.id) && categories[category.id] != nil {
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
        folderIDs = seen
        return groups
    }

    /// 文件 → 任务：路径对得上的是已有任务；访达里改名、挪动的按 inode 认回来，拾雨没开时挪的按文件名和大小认；
    /// 都认不出的是外来文件，建成已完成任务。外来文件从目录里消失就从列表去掉，拾雨下的保留（右键能重新下载）
    private func syncFiles(_ files: [FolderScan.File], groups: [[String]: UUID], initial: Bool, changed: inout Bool) {
        var byPath: [String: Int] = [:]
        for (i, item) in items.enumerated() {
            if let path = item.destination?.standardizedFileURL.path, byPath[path] == nil { byPath[path] = i }
        }
        let missing = items.indices.filter { i in
            items[i].status == .completed && items[i].destination.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true
        }
        var tracked: Set<UUID> = []
        var seen: [UInt64: UUID] = [:]
        var added: [DownloadItem] = []
        for file in files {
            let group = file.folder.isEmpty ? nil : groups[file.folder]
            guard file.folder.isEmpty || group != nil else { continue }
            let movedID = fileIDs[file.inode].flatMap { id in missing.first { items[$0].id == id } }
            let index = byPath[file.url.standardizedFileURL.path] ?? movedID ?? missing.first {
                items[$0].destination?.lastPathComponent == file.url.lastPathComponent && items[$0].size == file.size
            }
            if let i = index, !tracked.contains(items[i].id) {
                tracked.insert(items[i].id)
                seen[file.inode] = items[i].id
                guard items[i].status == .completed else { continue }
                if items[i].inode != file.inode {
                    items[i].inode = file.inode
                    changed = true
                }
                if items[i].destination?.standardizedFileURL.path != file.url.standardizedFileURL.path {
                    items[i].destination = file.url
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
            var item = DownloadItem(name: file.url.lastPathComponent, destination: file.url,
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
