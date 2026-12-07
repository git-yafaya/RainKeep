// 自定义分类：新建、改名、删除、手动归类，以及按习惯自动归类和挪文件
import AppKit
import RainkeepCore

extension DownloadStore {
    func level(of selection: SidebarSelection) -> Int {
        switch selection {
        case .all: 1
        case .type: 2
        case .group(let id): categories.depth(of: id)
        }
    }

    /// 同级重名会落到同一个文件夹，所以默认名也加序号
    func newCategory(parent: UUID?) {
        let name = Naming.uniqueName(language.pick("未命名分类", "Untitled Category"),
                                     taken: Set(categories.children(of: parent).map(\.name)))
        guard let category = categories.add(name, parent: parent) else { return }
        renaming = category.id
        justCreated = category.id
        save()
    }

    /// 名字为空保持原名；含 / 或 : 这类不能当文件夹名的字符时也保持原名，并说明原因
    func rename(_ id: UUID, to name: String) {
        let blank = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let old = folder(of: id)
        if categories.rename(id, to: name) {
            if !moveFolder(of: id, from: old) { categories.rename(id, to: old.lastPathComponent) }
        } else if !blank {
            showToast(language.pick("分类名不能包含 / 或 :", "Category name cannot contain / or :"), long: true)
        }
        renaming = nil
        justCreated = nil
        save()
    }

    /// 改名时按 Esc：刚新建还没起名的分类直接撤回，已有的分类保持原名
    func cancelRename(_ id: UUID) {
        if justCreated == id {
            removeIfEmpty(folder(of: id))
            categories.remove(id)
        }
        renaming = nil
        justCreated = nil
        save()
    }

    /// 删分类连同子分类，里面的任务保留、只是不再归类；文件夹就是分类，所以下完的文件挪回下载目录，空文件夹删掉
    func deleteCategory(_ id: UUID) {
        guard let name = categories[id]?.name else { return }
        let folder = folder(of: id)
        dropCategory(id)
        for item in items where item.destination?.path.hasPrefix(folder.path + "/") == true {
            relocate(item.id, ungrouped: true)
        }
        removeIfEmpty(folder)
        save()
        showToast(language.pick("已删除分类「\(name)」，其中任务已保留", "Deleted “\(name)” (tasks kept)"))
    }

    /// 手动归类：已下完的文件立刻挪进分类文件夹（不放进分类就挪回下载目录），没下完的等下完再挪
    func assign(_ id: UUID, to group: UUID?) {
        guard let i = items.firstIndex(where: { $0.id == id }),
              items[i].group != group || items[i].autoSorted != false else { return }
        let changed = items[i].group != group
        learnMove(i, to: group)
        items[i].bt?.chosenFolder = nil
        items[i].group = group
        items[i].autoSorted = false
        if changed, let group, let name = categories[group]?.name {
            relocate(id)
            showToast(language.pick("已移到「\(name)」", "Moved to “\(name)”"))
        } else if changed {
            relocate(id, ungrouped: true)
        }
        save()
    }

    /// 手动换分类（拾雨里拖，或访达里挪文件）：给新分类加票，自动归错的给原分类扣票
    func learnMove(_ i: Int, to group: UUID?) {
        guard settings.learn, items[i].group != group else { return }
        let features = items[i].features
            ?? LearnFeatures.make(url: items[i].url, referrer: nil, fileName: items[i].name)
        if items[i].autoSorted == true, let wrong = items[i].group { learner.retract(features, from: wrong) }
        if let group { learner.record(features, to: group) }
    }

    /// 删分类连同子孙，里面的任务不再归类
    func dropCategory(_ id: UUID) {
        let removed = categories.remove(id)
        learner.forget(removed)
        for i in items.indices where items[i].group.map(removed.contains) == true { items[i].group = nil }
        if case .group(let selected) = selection, removed.contains(selected) { selection = .all }
    }

    /// 分类改名后磁盘上的文件夹跟着改，任务路径一起换；改不了返回 false，调用方把名字改回去
    private func moveFolder(of id: UUID, from old: URL) -> Bool {
        let new = folder(of: id)
        guard old.path != new.path, FileManager.default.fileExists(atPath: old.path) else { return true }
        let prefix = old.path + "/"
        // 正在写的文件跟着文件夹走了，引擎下完会找不到
        guard !items.contains(where: { $0.status == .downloading && $0.destination?.path.hasPrefix(prefix) == true }) else {
            showToast(language.pick("分类里有正在下载的任务，下完再改名", "Wait for downloads in this category to finish"), long: true)
            return false
        }
        do {
            try FileManager.default.moveItem(at: old, to: new)
        } catch {
            showToast(language.pick("文件夹改名失败：", "Couldn't rename the folder: ") + error.localizedDescription, long: true)
            return false
        }
        for i in items.indices {
            guard let path = items[i].destination?.path, path.hasPrefix(prefix) else { continue }
            items[i].destination = new.appending(path: String(path.dropFirst(prefix.count)))
        }
        return true
    }

    /// 只剩空子文件夹和 .DS_Store 这类隐藏文件时才删，否则留着（下次扫描会把它当回分类）
    private func removeIfEmpty(_ folder: URL) {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path),
              let walker = files.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
        else { return }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true {
            return
        }
        do {
            try files.removeItem(at: folder)
        } catch {
            showToast(language.pick("删除文件夹失败：", "Couldn't delete the folder: ") + error.localizedDescription)
        }
    }

    /// 下完按文件内容再判断一次；用户手动归过类的不动。返回改了的分类
    func resort(_ id: UUID) -> CategoryLearner.Suggestion? {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].autoSorted != false,
              items[i].bt?.isDirectory != true,
              items[i].group == nil || items[i].autoSorted == true, let file = items[i].destination else { return nil }
        let content: [String]
        do {
            content = try ContentFingerprint.features(of: file)
        } catch {
            // 内容读不出来（比如 JSON 写坏了）只是少了内容特征，照链接特征的结果走，不打扰用户
            content = []
        }
        guard !content.isEmpty else { return nil }
        let features = (items[i].features ?? LearnFeatures.make(url: items[i].url, referrer: nil, fileName: items[i].name))
            + content
        items[i].features = features
        guard let suggestion = learner.suggest(features, in: categories),
              suggestion.category != items[i].group else { return nil }
        items[i].group = suggestion.category
        items[i].autoSorted = true
        return suggestion
    }

    /// 「已按习惯归入『世界书』· 文件内容相似」：说明是按哪条习惯分的
    func sortedMessage(_ suggestion: CategoryLearner.Suggestion) -> String {
        let name = categories[suggestion.category]?.name ?? ""
        let kind = suggestion.reason.prefix { $0 != ":" }
        let value = suggestion.reason.drop { $0 != ":" }.dropFirst()
        let reason = switch kind {
        case "json", "png": language.pick("文件内容相似", "similar content")
        case "ext": language.pick(".\(value) 文件", ".\(value) files")
        case "word": language.pick("文件名含「\(value)」", "name contains “\(value)”")
        default: language.pick("来自 \(value.prefix { $0 != "/" })", "from \(value.prefix { $0 != "/" })")
        }
        return language.pick("已按习惯归入「\(name)」· \(reason)", "Auto-sorted into “\(name)” · \(reason)")
    }

    /// 已完成且归了分类的文件挪到分类对应的文件夹，重名自动加序号；
    /// ungrouped 时没分类的也挪（挪回下载目录），下完时不传，免得把浏览器里另选位置的文件挪走
    func relocate(_ id: UUID, ungrouped: Bool = false) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].status == .completed,
              items[i].group != nil || ungrouped, let source = items[i].destination,
              FileManager.default.fileExists(atPath: source.path) else { return }
        let dir = directory(for: items[i])
        guard source.deletingLastPathComponent().standardizedFileURL != dir.standardizedFileURL else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = Naming.uniqueName(source.lastPathComponent, taken: takenNames(in: dir))
            let target = dir.appending(path: name)
            try FileManager.default.moveItem(at: source, to: target)
            items[i].destination = target
            items[i].name = name
            if items[i].bt?.isDirectory == true { items[i].inode = FolderScan.inode(of: target) }
        } catch {
            showToast(language.pick("移动文件失败：", "Couldn't move the file: ") + error.localizedDescription)
        }
    }
}
