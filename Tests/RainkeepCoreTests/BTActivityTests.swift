import CoreServices
import Foundation
import Observation
import RainkeepCore
import Testing
@testable import Rainkeep

struct BTActivityTests {
    @Test func onlyStagingAndPartialEventsSkipFolderScan() {
        let filter = FolderWatcher.ScanFilter(URL(fileURLWithPath: "/tmp", isDirectory: true))
        let staging = "/tmp/.rainkeep-bt/id/movie"
        #expect(!filter.needsScan(["/tmp/.rainkeep-bt", staging, staging + ".aria2", "/tmp/other.part.json"]))
        #expect(!filter.needsScan(["/private/tmp/.rainkeep-bt/id/movie.aria2"]))
        #expect(filter.needsScan([staging, "/tmp/movie", "/tmp/other.part"]))
        #expect(filter.needsScan(["/tmp/.rainkeep-bt-old/movie"]))
        #expect(filter.needsScan(["/tmp/movie.aria2"]))
        #expect(filter.needsScan([staging], flags: FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)))
        #expect(filter.needsScan([], flags: FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)))
    }

    private func status(name: String = "album", mode: String = "single", speed: Int = 0,
                        received: Int = 12, size: Int = 40) throws -> Aria2Status {
        let reply: [String: Any] = [
            "gid": "test", "status": "active", "totalLength": String(size),
            "completedLength": String(received), "downloadSpeed": String(speed),
            "bittorrent": ["mode": mode, "info": ["name": name]],
        ]
        return try JSONDecoder().decode(Aria2Status.self, from: JSONSerialization.data(withJSONObject: reply))
    }

    @MainActor @Test func unchangedBTProgressDoesNotNotifyObservers() throws {
        let store = DownloadStore(stateFile: nil)
        var item = DownloadItem(name: "magnet", size: 0, status: .downloading)
        item.bt = BTDownload(stagingRoot: FileManager.default.temporaryDirectory, chosenFolder: nil)
        store.items = [item]
        let active = try status(speed: 5)
        store.applyBTProgress(active, to: item.id)
        #expect(store.items[0].name == "album")
        #expect(store.items[0].received == 12)
        #expect(store.items[0].size == 40)

        let changed = DispatchSemaphore(value: 0)
        withObservationTracking { _ = store.items } onChange: { changed.signal() }
        store.applyBTProgress(active, to: item.id)
        #expect(changed.wait(timeout: .now()) == .timedOut)
        store.applyBTProgress(try status(), to: item.id)
        #expect(changed.wait(timeout: .now()) == .success)
        #expect(store.items[0].speed == 0)

        store.items[0].message = "retrying"
        store.applyBTProgress(try status(), to: item.id)
        #expect(store.items[0].message == nil)
        store.applyBTProgress(try status(mode: "multi"), to: item.id)
        #expect(store.items[0].bt?.isDirectory == true)
        store.applyBTProgress(try status(name: "series", mode: "multi"), to: item.id)
        #expect(store.items[0].name == "series")
        store.applyBTProgress(try status(name: "series", mode: "multi", received: 13), to: item.id)
        #expect(store.items[0].received == 13)
        store.applyBTProgress(try status(name: "series", mode: "multi", received: 13, size: 41), to: item.id)
        #expect(store.items[0].size == 41)
    }

    @MainActor @Test func metadataAndIdleConnectionsDescribeProgressWithoutCountingMetadataBytes() throws {
        let store = DownloadStore(stateFile: nil)
        store.settings.language = .zh
        var item = DownloadItem(name: "magnet", size: 0, status: .downloading)
        item.bt = BTDownload(stagingRoot: FileManager.default.temporaryDirectory, chosenFolder: nil)
        store.items = [item]
        var reply: [String: Any] = [
            "gid": "test", "status": "active", "totalLength": "16384", "completedLength": "256",
            "downloadSpeed": "0", "connections": "0",
        ]
        func progress(fetching: Bool = false) throws -> String {
            let status = try JSONDecoder().decode(Aria2Status.self, from: JSONSerialization.data(withJSONObject: reply))
            store.applyBTProgress(status, to: item.id, fetchingTorrent: fetching)
            return Format.summary(store.items[0], .zh)
        }
        #expect(try progress(fetching: true) == "正在下载种子文件…")
        #expect(try progress() == "正在获取种子信息…")
        #expect(store.items[0].received == 0)
        reply["bittorrent"] = ["mode": "single", "info": ["name": "file"]]
        #expect(try progress() == "正在寻找下载源… · 256 B / 16 KB")
        reply["connections"] = "3"
        #expect(try progress().hasPrefix("等待数据（3 个连接）"))
        reply["verifyIntegrityPending"] = "true"
        #expect(try progress().hasPrefix("等待校验…"))
        reply["verifyIntegrityPending"] = nil
        reply["verifiedLength"] = "0"
        #expect(try progress().hasPrefix("正在校验文件…"))
        reply["verifiedLength"] = nil
        reply["downloadSpeed"] = "512"
        #expect(try progress().hasPrefix("512 B/s"))
        #expect(store.items[0].message == nil)
    }
}
