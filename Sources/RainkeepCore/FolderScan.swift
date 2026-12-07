// 扫描下载目录：列出能当分类的文件夹和其中的文件，供 App 和磁盘双向同步
import Foundation

public struct FolderScan: Sendable {
    public struct Folder: Sendable, Equatable {
        /// 相对下载目录的路径，第一段是顶级分类
        public let path: [String]
        public let inode: UInt64
    }

    public struct File: Sendable, Equatable {
        public let url: URL
        /// 所在分类文件夹的路径；空表示在根目录或类型文件夹里
        public let folder: [String]
        public let inode: UInt64
        public let size: Int64
    }

    /// 浏览器和拾雨自己的半成品
    private static let partialExtensions: Set<String> = ["part", "crdownload", "download"]

    /// 上级在前、下级在后
    public private(set) var folders: [Folder] = []
    public private(set) var files: [File] = []

    /// 根目录读不出来（比如外接硬盘拔了）返回 nil，调用方不能据此当成文件全没了
    /// typeFolders：根目录下按类型建的文件夹，里面的文件算未分类，子文件夹不看
    public init?(root: URL, maxDepth: Int, typeFolders: Set<String>, taskDirectories: Set<UInt64> = []) {
        guard (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
        walk(root, path: [], maxDepth: maxDepth, typeFolders: typeFolders, taskDirectories: taskDirectories)
    }

    private mutating func walk(_ dir: URL, path: [String], maxDepth: Int, typeFolders: Set<String>,
                               taskDirectories: Set<UInt64>) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []  // 读不了的子文件夹当空的
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: keys)
            let inode = Self.inode(of: url)
            guard inode != 0 else { continue }  // 列出来之后又没了
            if values?.isDirectory == true, taskDirectories.contains(inode) {
                files.append(File(url: url, folder: path, inode: inode, size: 0))
                continue
            }
            if values?.isDirectory == true, values?.isPackage != true {
                if path.isEmpty, typeFolders.contains(name) {
                    walk(url, path: [], maxDepth: 0, typeFolders: [], taskDirectories: taskDirectories)
                } else if path.count < maxDepth {
                    folders.append(Folder(path: path + [name], inode: inode))
                    walk(url, path: path + [name], maxDepth: maxDepth, typeFolders: [], taskDirectories: taskDirectories)
                }
                continue
            }
            guard Naming.partialBaseName(name) == nil,
                  !Self.partialExtensions.contains((name as NSString).pathExtension.lowercased()) else { continue }
            files.append(File(url: url, folder: path, inode: inode, size: Int64(values?.fileSize ?? 0)))
        }
    }

    /// 改名、挪位置都不变，用来认出访达里改过名的文件和文件夹
    public static func inode(of url: URL) -> UInt64 {
        var info = stat()
        return lstat(url.path, &info) == 0 ? UInt64(info.st_ino) : 0
    }
}
