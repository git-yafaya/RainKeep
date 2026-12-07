// 存盘兼容测试：1.0 起 state.json 格式固定，改字段时这里会先报错
import Foundation
import Testing
@testable import RainkeepCore

/// 1.0 写出的 state.json 原样冻结在这里，不要改它；格式变了就加新样本，不改旧样本
private let state10 = #"""
{
  "categories" : { "items" : [ { "id" : "11111111-1111-1111-1111-111111111111", "name" : "世界书" } ] },
  "items" : [
    {
      "destination" : "file:///Users/demo/Downloads/%E5%8E%8B%E7%BC%A9%E5%8C%85/big.zip",
      "id" : "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
      "message" : "网络中断，正在重试",
      "name" : "big.zip", "received" : 400, "size" : 1000, "speed" : 123,
      "status" : "downloading", "url" : "https://example.com/big.zip"
    },
    {
      "id" : "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB",
      "message" : "服务器返回 404",
      "name" : "bad.mp4", "received" : 0, "size" : 0, "speed" : 0,
      "status" : "failed", "url" : "https://example.com/bad.mp4"
    },
    {
      "autoSorted" : true,
      "destination" : "file:///Users/demo/Downloads/%E4%B8%96%E7%95%8C%E4%B9%A6/card.json",
      "features" : [ "ext:json", "site:example.com" ],
      "group" : "11111111-1111-1111-1111-111111111111",
      "id" : "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC",
      "name" : "card.json", "received" : 10, "size" : 10, "speed" : 0,
      "status" : "completed", "url" : "https://example.com/card.json"
    }
  ],
  "learner" : {
    "votes" : { "ext:json" : [ "11111111-1111-1111-1111-111111111111", { "count" : 1, "updated" : 800000000 } ] }
  },
  "settings" : {
    "classify" : true, "downloadDir" : "file:///Users/demo/Downloads", "language" : "en", "learn" : true,
    "maxActive" : 5, "menuBar" : true, "notify" : true, "textSize" : 15, "theme" : "gardenia", "threads" : 8
  }
}
"""#

@Test func restoresState10() throws {
    let state = try SavedState.restore(from: Data(state10.utf8))
    #expect(state.settings.downloadDir.path == "/Users/demo/Downloads")
    #expect(state.settings.maxActive == 5)
    #expect(state.settings.threads == 8)
    #expect(state.settings.theme == .gardenia)
    #expect(state.settings.textSize == 15)
    #expect(state.settings.language == .en)

    let group = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    #expect(state.categories?[group]?.name == "世界书")
    #expect(state.learner != nil)

    let (running, failed, done) = (state.items[0], state.items[1], state.items[2])
    // 上次没下完的重新排队，速度和重试提示清掉
    #expect(running.status == .queued)
    #expect(running.speed == 0)
    #expect(running.message == nil)
    #expect(running.received == 400)
    #expect(running.destination?.path == "/Users/demo/Downloads/压缩包/big.zip")
    // 失败原因要留着给用户看
    #expect(failed.status == .failed)
    #expect(failed.message == "服务器返回 404")
    #expect(done.status == .completed)
    #expect(done.group == group)
    #expect(done.features == ["ext:json", "site:example.com"])
    #expect(done.autoSorted == true)
}

/// 1.0 之前的存盘：没有分类和习惯，设置缺字段，字号还是旧的 fontSize
@Test func restoresPre10State() throws {
    let json = #"{ "items" : [], "settings" : { "maxActive" : 2, "fontSize" : "large" } }"#
    let state = try SavedState.restore(from: Data(json.utf8))
    #expect(state.categories == nil)
    #expect(state.learner == nil)
    #expect(state.settings.maxActive == 2)
    #expect(state.settings.textSize == TextSize.base)
    #expect(state.settings.theme == .system)
    #expect(state.settings.notify)
}

@Test func savedStateRoundTrips() throws {
    let original = try SavedState.restore(from: Data(state10.utf8))
    let again = try SavedState.restore(from: original.encoded())
    #expect(again.settings == original.settings)
    #expect(again.categories == original.categories)
    #expect(again.learner == original.learner)
    #expect(again.items.map(\.id) == original.items.map(\.id))
}

@Test func brokenBackupUsesSameDirectoryAndUnixSeconds() {
    let file = URL(fileURLWithPath: "/tmp/Rainkeep/state.json")
    let backup = SavedState.brokenBackupURL(for: file, at: Date(timeIntervalSince1970: 1_750_000_000.9))
    #expect(backup.path == "/tmp/Rainkeep/state.broken-1750000000.json")
}

/// BT 任务和旧的 HTTP .torrent 记录可以共存，重启只重新排队正在下载的任务。
@Test func restoresAndRoundTripsBTState() throws {
    let sample = #"""
    {"settings":{},"items":[
      {"id":"AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA","name":"movie","url":"magnet:?xt=urn:btih:01234567",
       "size":1000,"received":400,"speed":32,"status":"downloading","bt":{"stagingRoot":"file:///tmp/Download/"}},
      {"id":"BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB","name":"resume.torrent","url":"file:///tmp/resume.torrent",
       "size":0,"received":0,"speed":0,"status":"paused","bt":{"stagingRoot":"file:///tmp/Download/"}},
      {"id":"CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC","name":"album.png","url":"https://example.org/download",
       "destination":"file:///tmp/out/album.png","inode":42,"size":10,"received":10,"speed":0,"status":"completed",
       "bt":{"stagingRoot":"file:///tmp/out/","chosenFolder":"file:///tmp/out/","isDirectory":true}},
      {"id":"DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD","name":"legacy.torrent","url":"https://example.org/legacy.torrent",
       "size":0,"received":0,"speed":0,"status":"paused"}
    ]}
    """#
    let original = try SavedState.restore(from: Data(sample.utf8))
    let again = try SavedState.restore(from: original.encoded())
    for state in [original, again] {
        let (magnet, local, folder, legacy) = (state.items[0], state.items[1], state.items[2], state.items[3])
        #expect(magnet.status == .queued && magnet.speed == 0 && magnet.received == 400)
        #expect(magnet.url?.scheme == "magnet")
        #expect(magnet.bt?.stagingDirectory(for: magnet.id).path == "/tmp/Download/.rainkeep-bt/AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")
        #expect(local.status == .paused && local.url?.isFileURL == true)
        #expect(folder.bt?.chosenFolder?.path == "/tmp/out" && folder.inode == 42)
        #expect(folder.category == .other)
        #expect(legacy.bt == nil)
    }
}
