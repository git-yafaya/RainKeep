// 界面状态与任务列表：任务增删、外观、存盘；分类见 DownloadStore+Categories，调度见 DownloadStore+Engine
import AppKit
import RainkeepCore
import Foundation
import Network
import Observation

/// 新任务：浏览器接管来的会带文件名和请求头
private struct NewTask {
    var url: URL
    var fileName: String?
    var referrer: URL?
    var headers: [String: String] = [:]
    /// 浏览器「另存为」里选的文件夹，有就不按分类放
    var folder: URL?
}

@MainActor
@Observable
final class DownloadStore {
    private static let toastDuration = Duration.milliseconds(2000)
    /// 报错、归类依据这类要读一会儿的提示
    private static let longToastDuration = Duration.milliseconds(3600)
    private static let longToastLength = 18

    var items: [DownloadItem] = []
    var settings = AppSettings() {
        didSet {
            if settings.notify, !oldValue.notify { SystemNotice.requestPermission() }
            if settings.background != oldValue.background { loadBackground() }
            if settings.theme != oldValue.theme || settings.background != oldValue.background { applyAppearance() }
            if settings.downloadDir != oldValue.downloadDir { watchDownloads() }
            reschedule()
        }
    }
    var categories = CategoryTree()
    var selection = SidebarSelection.all
    var statusFilter: StatusFilter = .all
    var dialog: Dialog?
    var toastText: String?
    /// 等用户确认删除的任务，底部显示确认条
    var pendingDelete: UUID?
    /// 正在侧栏里改名的分类
    var renaming: UUID?
    /// 刚新建、还没确认名字的分类；改名时按 Esc 就撤回
    var justCreated: UUID?
    private(set) var backgroundImage: NSImage?
    private var backgroundIsBright = true
    /// 浏览器扩展最近一次连上的记录，nil 表示还没连上过
    var browserLink: ExtensionLink?
    /// 更新检测的进度，设置行和顶栏天气图标共用
    var update = UpdatePhase.idle

    @ObservationIgnored var learner = CategoryLearner()
    /// 浏览器带来的 Cookie 等请求头只放内存，不写进存盘文件
    @ObservationIgnored var headers: [UUID: [String: String]] = [:]
    /// 服务器在 Content-Disposition 里给的文件名，下完时用
    @ObservationIgnored var serverNames: [UUID: String] = [:]

    /// 关掉主窗口后点 Dock 图标时用来重新打开；由主窗口第一次出现时填上
    @ObservationIgnored var openMainWindow: (() -> Void)?
    @ObservationIgnored private var toastToken = 0
    @ObservationIgnored var jobs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var removingDestinations: Set<URL> = []
    @ObservationIgnored var speedSamples: [UUID: (time: ContinuousClock.Instant, received: Int64)] = [:]
    /// 网络每恢复一次加一，等待重试的任务看到变化就立刻续传
    @ObservationIgnored var networkGeneration = 0
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private(set) var stateFile: URL?
    @ObservationIgnored var aria2: BTDaemon?
    @ObservationIgnored var btTransfers: [UUID: BTTransfer] = [:]
    @ObservationIgnored var btImports: [UUID: Task<Void, Error>] = [:]
    /// 从列表移除后，等 aria2 停止、断点清理完成才从存盘移除。中途退出时可从暂停状态重试。
    @ObservationIgnored private var pendingBTRemovals: [UUID: DownloadItem] = [:]
    @ObservationIgnored var watcher: FolderWatcher?
    /// 上次扫描时各文件夹、文件的 inode 对应哪个分类、任务；访达里改名、挪动后靠它认回来
    @ObservationIgnored var folderIDs: [UInt64: UUID] = [:]
    @ObservationIgnored var fileIDs: [UInt64: UUID] = [:]
    /// 文件还在下载目录里的任务
    @ObservationIgnored var mirrored: Set<UUID> = []

    init(stateFile: URL? = DownloadStore.defaultStateFile()) {
        self.stateFile = stateFile
        guard let stateFile else { return }
        do {
            let saved = try SavedState.restore(from: Data(contentsOf: stateFile))
            settings = saved.settings
            categories = saved.categories ?? CategoryTree()
            learner = saved.learner ?? CategoryLearner()
            items = saved.items
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            let backup = SavedState.brokenBackupURL(for: stateFile)
            do {
                try FileManager.default.moveItem(at: stateFile, to: backup)
                showToast(language.pick("任务列表读取失败，原件已保存在 ", "Couldn't read saved tasks. Original saved as ") + backup.lastPathComponent)
            } catch {
                self.stateFile = nil
                showToast(language.pick("备份任务列表失败，已停止保存：", "Couldn't back up saved tasks. Saving is disabled: ") + error.localizedDescription)
            }
        }
        loadBackground()
    }

    // MARK: 派生数据

    var language: Language { settings.language ?? .system }
    /// 启动时的语言，给窗口标题这类不随设置刷新的地方用
    @ObservationIgnored private(set) lazy var launchLanguage = language

    var theme: Theme {
        Theme.make(settings.theme, textSize: settings.textSize,
                   backgroundIsBright: backgroundImage == nil ? nil : backgroundIsBright)
    }

    /// 未完成在上、已完成在下，各段内部最新添加的排最前；排队调度仍按 items 原顺序
    var visibleItems: [DownloadItem] {
        let matched = items.filter { isVisible($0) }
        return matched.filter { $0.status != .completed }.reversed() + matched.filter { $0.status == .completed }.reversed()
    }

    private func isVisible(_ item: DownloadItem) -> Bool {
        matches(item, selection) && (statusFilter == .all || (statusFilter == .done) == (item.status == .completed))
    }

    /// 当前侧栏范围里有没有已完成的任务，决定「清空已完成记录」出不出现
    var hasCompletedInSelection: Bool {
        items.contains { $0.status == .completed && matches($0, selection) && !isMirrored($0) }
    }

    /// 筛选条件变了列表才重建、播入场动画
    var filterKey: String { "\(selection)-\(statusFilter)" }

    var title: String {
        switch selection {
        case .all: language.pick("全部", "All")
        case .type(let type): type.name(language)
        case .group(let id): categories[id]?.name ?? ""
        }
    }

    var activeItems: [DownloadItem] { items.filter { $0.status == .downloading } }
    var totalSpeed: Double { activeItems.reduce(0) { $0 + $1.speed } }
    var isRunning: Bool { items.contains { $0.status == .downloading || $0.status == .queued } }
    var hasPaused: Bool { items.contains { $0.status == .paused } }

    func count(for selection: SidebarSelection) -> Int {
        items.filter { matches($0, selection) }.count
    }

    /// 选中上级分类时连子孙分类的任务一起显示
    private func matches(_ item: DownloadItem, _ selection: SidebarSelection) -> Bool {
        switch selection {
        case .all: true
        case .type(let type): item.category == type
        case .group(let id): item.group.map { categories.subtree(of: id).contains($0) } ?? false
        }
    }

    func groupName(of item: DownloadItem) -> String? {
        item.group.flatMap { categories[$0]?.name }
    }

    var downloadDirDisplay: String {
        (settings.downloadDir.path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: 操作

    func present(_ dialog: Dialog) { self.dialog = dialog }
    func dismissDialog() { dialog = nil }

    /// 开始工作：监听网络、续传上次没下完的任务
    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkGeneration += 1 }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor
        if settings.notify { SystemNotice.requestPermission() }
        applyAppearance()
        reschedule()
        watchDownloads(remembered: true)
    }

    /// revealing：用户手动添加（弹窗、拖拽）时，新任务若被当前筛选藏住就切回能看到它的视图
    @discardableResult
    func add(urls: [URL], revealing: Bool = false) -> [UUID] {
        let ids = add(urls.map { NewTask(url: $0) })
        if revealing { reveal(ids) }
        return ids
    }

    private func reveal(_ ids: [UUID]) {
        let added = items.filter { ids.contains($0.id) }
        guard !added.isEmpty, !added.contains(where: isVisible) else { return }
        if statusFilter == .done { statusFilter = .all }
        if !added.contains(where: isVisible) { selection = .all }
    }

    /// 浏览器扩展经 rainkeep://add 交来的下载；链接不合法直接拒绝
    func handle(_ url: URL) {
        if (url.isFileURL || url.scheme?.lowercased() == "magnet"), BitTorrent.accepts(url) {
            add(urls: [url], revealing: true)
            return
        }
        guard let request = BrowserRequest.parse(url) else {
            showToast(language.pick("无法识别的下载请求", "Unrecognized download request"))
            return
        }
        add([NewTask(url: request.url, fileName: request.filename, referrer: request.referrer.flatMap(URL.init(string:)),
                     headers: request.headers, folder: request.directory.flatMap(chosenFolder))])
    }

    /// 浏览器默认的下载文件夹不算用户另选的位置，照拾雨的分类放
    private func chosenFolder(_ path: String) -> URL? {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard Naming.isSafeSaveFolder(path, home: files.homeDirectoryForCurrentUser),
              files.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let defaults = [settings.downloadDir, files.urls(for: .downloadsDirectory, in: .userDomainMask)[0]]
        return defaults.contains { $0.standardizedFileURL.path == folder.path } ? nil : folder
    }

    /// 学过习惯的新任务先按链接放进对应分类，下完再按内容复判
    @discardableResult
    private func add(_ tasks: [NewTask]) -> [UUID] {
        var learned: CategoryLearner.Suggestion?
        var ids: [UUID] = []
        for task in tasks {
            let magnet = task.url.scheme?.lowercased() == "magnet"
            let fileName = magnet ? BitTorrent.magnetName(task.url) : task.fileName ?? Naming.fileName(from: task.url)
            var item = DownloadItem(name: fileName, url: task.url, size: 0)
            if BitTorrent.accepts(task.url, filename: task.fileName) {
                var root = settings.downloadDir
                if let folder = task.folder, !folder.standardizedFileURL.pathComponents.starts(with: root.standardizedFileURL.pathComponents) {
                    root = folder
                }
                item.bt = BTDownload(stagingRoot: root, chosenFolder: task.folder)
                if task.url.isFileURL {
                    do { try importTorrent(task.url, for: item.id) }
                    catch { item.status = .failed; item.message = describe(error) }
                }
            }
            item.features = LearnFeatures.make(url: task.url, referrer: task.referrer, fileName: item.bt == nil ? fileName : "")
            if task.fileName == nil { item.guessedName = true }
            let destination: URL
            if let folder = task.folder {
                item.autoSorted = false  // 用户亲自选的位置，下完也不按习惯挪走
                destination = folder.appending(path: Naming.uniqueName(item.name, taken: takenNames(in: folder)))
            } else {
                if settings.learn, let suggestion = learner.suggest(item.features ?? [], in: categories) {
                    item.group = suggestion.category
                    item.autoSorted = true
                    learned = suggestion
                }
                destination = availableDestination(for: item)
            }
            item.name = destination.lastPathComponent
            item.destination = destination
            if !task.headers.isEmpty { headers[item.id] = task.headers }
            if item.bt != nil, Naming.isWebURL(task.url), BitTorrent.requiresScopedHeaders(task.headers) {
                // 登录或一次性链接的描述文件先收好，排队期间退出也能使用已取得的原件。
                let id = item.id
                btImports[id] = Task { try await cacheTorrent(task.url, headers: task.headers, for: id) }
            }
            items.append(item)
            ids.append(item.id)
        }
        reschedule()
        if let learned, tasks.count == 1 {
            showToast(sortedMessage(learned))
        } else {
            showToast(language.pick("已添加 \(tasks.count) 个任务", "Added \(tasks.count) \(tasks.count == 1 ? "task" : "tasks")"))
        }
        return ids
    }

    /// 行内主按钮：下载/排队→暂停，暂停/失败→重新排队，已完成→在访达中显示
    func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[i].status {
        case .downloading, .queued:
            items[i].status = .paused
            items[i].speed = 0
            items[i].message = nil
        case .paused, .failed:
            items[i].status = .queued
            items[i].message = nil
        case .completed:
            if let file = existingFile(of: items[i]) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        reschedule()
    }

    /// 双击或右键「打开」：用系统默认应用打开下好的文件
    func open(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), let file = existingFile(of: item) else { return }
        NSWorkspace.shared.open(file)
    }

    /// 文件还在原处就返回路径；被移走或删掉了提示一句，右键菜单里会出「重新下载」
    private func existingFile(of item: DownloadItem) -> URL? {
        guard let file = item.destination, FileManager.default.fileExists(atPath: file.path) else {
            showToast(language.pick("文件已被移动或删除", "File was moved or deleted"), long: true)
            return nil
        }
        return file
    }

    /// 已完成但文件不见了：从头重新排队下载
    func redownload(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].url != nil else { return }
        items[i].received = 0
        items[i].size = 0
        items[i].message = nil
        items[i].status = .queued
        reschedule()
    }

    /// 只从列表里清掉当前侧栏范围内的完成记录，磁盘上的文件不动；文件还在下载目录里的跟着磁盘走，不清
    func clearCompleted() {
        let before = items.count
        for item in items where item.bt != nil && item.status == .completed && matches(item, selection) && !isMirrored(item) {
            Task {
                do { try await cleanBTFiles(item) }
                catch { showToast(describe(error), long: true) }
            }
        }
        items.removeAll { $0.status == .completed && matches($0, selection) && !isMirrored($0) }
        let cleared = before - items.count
        guard cleared > 0 else { return }
        reschedule()
        showToast(language.pick("已清空 \(cleared) 条完成记录，文件已保留",
                                "Cleared \(cleared) completed \(cleared == 1 ? "task" : "tasks") (files kept)"))
    }

    func copyLink(_ id: UUID) {
        guard let url = items.first(where: { $0.id == id })?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        showToast(language.pick("已复制链接", "Link copied"))
    }

    /// 移除任务；没下完的顺手删掉临时文件，已完成的文件保留
    func remove(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        let job = jobs.removeValue(forKey: id)
        job?.cancel()
        let pendingImport = btImports.removeValue(forKey: id)
        pendingImport?.cancel()
        let requestHeaders = headers.removeValue(forKey: id)
        serverNames[id] = nil
        if item.bt != nil, item.status != .completed {
            var paused = item
            paused.status = .paused
            paused.speed = 0
            paused.message = nil
            pendingBTRemovals[id] = paused
        }
        reschedule()
        if item.bt != nil {
            Task {
                await job?.value
                _ = await pendingImport?.result
                do {
                    try await stopBT(id, removing: true)
                    try await cleanBTFiles(item)
                    if pendingBTRemovals.removeValue(forKey: id) != nil { save() }
                } catch {
                    guard var retained = pendingBTRemovals.removeValue(forKey: id) else {
                        return showToast(describe(error), long: true)
                    }
                    retained.status = .failed
                    retained.message = language.pick("删除失败：", "Couldn't remove download: ") + describe(error)
                    headers[id] = requestHeaders
                    items.append(retained)
                    reschedule()
                }
            }
            return
        }
        guard item.status != .completed, let destination = item.destination else { return }
        removingDestinations.insert(destination)
        Task {
            // 等引擎停下、写完最后一次续传记录再删，免得删了又被写回来
            await job?.value
            defer { removingDestinations.remove(destination) }
            guard let url = item.url, DownloadEngine.hasCheckpoint(for: url, at: destination) else { return }
            let part = destination.appendingPathExtension("part")
            for file in [part, part.appendingPathExtension("json")] {
                // unlink 不会递归删除恰好同名的文件夹。
                if unlink(file.path) != 0 && errno != ENOENT {
                    let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    showToast(language.pick("删除断点失败：", "Couldn't remove partial download: ") + error.localizedDescription)
                    return
                }
            }
        }
    }

    /// 删除任务和文件：已下完的移到废纸篓（访达里能放回原处），没下完的连同临时文件删掉
    func confirmDelete() {
        let id = pendingDelete
        pendingDelete = nil
        guard let id, let item = items.first(where: { $0.id == id }) else { return }
        guard item.status == .completed, let file = item.destination,
              FileManager.default.fileExists(atPath: file.path) else { return remove(id) }
        do {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        } catch {
            return showToast(language.pick("移到废纸篓失败：", "Couldn't move to the Trash: ") + error.localizedDescription)
        }
        remove(id)
        showToast(language.pick("已将「\(item.name)」移到废纸篓", "Moved “\(item.name)” to the Trash"))
    }

    func pauseOrResumeAll() {
        let running = isRunning
        for i in items.indices {
            let status = items[i].status
            if running, status == .downloading || status == .queued {
                items[i].status = .paused
                items[i].speed = 0
                items[i].message = nil
            } else if !running, status == .paused {
                items[i].status = .queued
            }
        }
        reschedule()
    }

    // MARK: 外观

    /// 主题有固定深浅色时整个 App（含菜单、面板）跟着切，跟随系统时交还给系统
    /// 放到下一轮 runloop：在 SwiftUI 更新里同步改外观会触发重入刷新，递归到栈溢出
    func applyAppearance() {
        let name: NSAppearance.Name? = theme.scheme.map { $0 == .dark ? .darkAqua : .aqua }
        Task { @MainActor in
            guard let app = NSApp, app.appearance?.name != name else { return }
            app.appearance = name.flatMap(NSAppearance.init(named:))
        }
    }

    /// 读背景图并判断明暗；读不出来就当没设，提示一下
    private func loadBackground() {
        guard let url = settings.background else {
            backgroundImage = nil
            return
        }
        guard let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            backgroundImage = nil
            showToast(language.pick("无法读取背景图片", "Couldn't load the background image"))
            return
        }
        backgroundIsBright = ImageTone.isBright(cgImage)
        backgroundImage = image
    }

    /// long 不传时按字数判断，超过 18 个字的停久一点
    func showToast(_ text: String, long: Bool? = nil) {
        toastText = text
        toastToken += 1
        let token = toastToken
        let duration = long ?? (text.count > Self.longToastLength) ? Self.longToastDuration : Self.toastDuration
        Task {
            try? await Task.sleep(for: duration)
            if token == toastToken { toastText = nil }
        }
    }

    // MARK: 文件位置

    /// 有自定义分类放进分类路径，否则按设置决定要不要按类型分文件夹
    /// 类型文件夹名固定跟系统语言，临时切界面语言不会让下载目录里中英文文件夹分家
    func directory(for item: DownloadItem) -> URL {
        if let group = item.group, categories[group] != nil { return folder(of: group) }
        if let chosen = item.bt?.chosenFolder { return chosen }
        return settings.classify ? settings.downloadDir.appending(path: item.category.name(.system)) : settings.downloadDir
    }

    func availableDestination(for item: DownloadItem) -> URL {
        let dir = directory(for: item)
        return dir.appending(path: Naming.uniqueName(item.name, taken: takenNames(in: dir)))
    }

    /// 排队或移动目录期间同名文件可能被占用。只有自己的断点能继续写，其他文件都要避让。
    func httpDestination(_ proposed: URL, for id: UUID, source: URL) -> URL {
        let dir = proposed.deletingLastPathComponent()
        let name = proposed.lastPathComponent
        if !FileManager.default.fileExists(atPath: proposed.path),
           FileManager.default.fileExists(atPath: proposed.appendingPathExtension("part").path),
           !reservedNames(in: dir, excluding: id).contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            if DownloadEngine.hasCheckpoint(for: source, at: proposed) { return proposed }
            if let item = items.first(where: { $0.id == id }),
               item.bt == nil, item.status != .completed, item.url == source,
               item.destination?.standardizedFileURL.path == proposed.standardizedFileURL.path {
                do {
                    if try DownloadEngine.discardBrokenCheckpoint(for: item) { return proposed }
                } catch {
                    showToast(language.pick("清理旧断点失败：", "Couldn't remove partial download: ") + error.localizedDescription)
                }
            }
        }
        return dir.appending(path: Naming.uniqueName(name, taken: takenNames(in: dir, excluding: id)))
    }

    /// 成品、断点和仍在清理的路径都占用名字。
    func takenNames(in dir: URL, excluding id: UUID? = nil) -> Set<String> {
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []  // 目录还没建时为空
        return reservedNames(in: dir, excluding: id).union(onDisk).union(onDisk.compactMap(Naming.partialBaseName))
    }

    private func reservedNames(in dir: URL, excluding id: UUID?) -> Set<String> {
        let destinations = items.compactMap { $0.id == id ? nil : $0.destination } + removingDestinations
        let directory = dir.standardizedFileURL.path
        let planned = destinations
            .filter { $0.deletingLastPathComponent().standardizedFileURL.path == directory }
            .map(\.lastPathComponent)
        // 同一批任务分配名字时，前一个任务的断点可能还没落盘。
        // 既不能把别人的成品当断点写，也不能把自己的成品放在别人的断点上。
        var taken = Set(planned).union(planned.compactMap(Naming.partialBaseName))
        for name in planned {
            taken.insert(name + ".part")
            taken.insert(name + ".part.json")
        }
        return taken
    }

    // MARK: 存盘

    private static func defaultStateFile() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return support.appending(path: "Rainkeep/state.json")
    }

    /// 只在任务增删、状态变化、改设置时存；进度以引擎的 .part.json 为准，不用每次都存
    func save() {
        guard let stateFile else { return }
        do {
            try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let savedItems = items + pendingBTRemovals.values
            let data = try SavedState(items: savedItems, settings: settings, categories: categories, learner: learner).encoded()
            try data.write(to: stateFile, options: .atomic)
        } catch {
            showToast(language.pick("保存任务列表失败：", "Couldn't save tasks: ") + error.localizedDescription)
        }
    }
}
