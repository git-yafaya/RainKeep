# 拾雨 / Rainkeep

macOS 下载器 (SwiftUI, macOS 14+): 断点续传, 多线程分段, 按习惯自动分类, 接管浏览器下载. 作者 yafaya, MIT.
怎么跑, 目录结构见 [README.md](README.md); 界面规则以 [docs/UI.md](docs/UI.md) 为准. 本文件只记接手时容易踩的坑.

## 构建与测试

`xcode-select` 可能还指向 CommandLineTools (没有 SwiftUI 宏插件), 所有 swift 命令都加上 Xcode 工具链:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
./scripts/make-app.sh && open .build/Rainkeep.app   # 调试版 .app, 脚本内已设好 DEVELOPER_DIR
./scripts/make-dmg.sh                                # release 版 → dist/Rainkeep-<版本>.dmg
```

- 系统通知, 浏览器宿主注册都要正规 .app 包, 用 `swift run` 看不到这些功能.
- 首次 `make-app.sh` 会联网下载 aria2 1.37.0 源码 (校验 sha256), 打上 `scripts/aria2-*.patch` 后编译 (arm64, macOS 14), 缓存在 `.build/aria2/`. 删了 `.build` 就要重新编译.
- 签名用钥匙串里的自签名证书 `Rainkeep` (没有则退回临时签名, 可用 `RAINKEEP_SIGN_IDENTITY` 覆盖). 临时签名每次打包身份都变, 系统会重新弹 "访问下载文件夹" 的授权, 弹窗没人点时 App 卡在启动.
- 改完界面要真跑 `.app` 验证; 改 `RainkeepCore` 要跑 `swift test`.

## 工作流

- 新界面先在 `prototype/index.html` 画 (照 Mac 原生控件画), 用户确认后再搬到 SwiftUI; 改了界面规则同步 `docs/UI.md` 和原型.
- 已发布 1.3 (1.0 起): 下面的固定标识和 `state.json` 数据格式定下来了. 数据格式只加可选字段, 改动要能读旧数据, 不能读就写迁移. `SavedStateTests` 里冻结着 1.0 的存盘样本, 不要改它; 格式变了就加新样本.
- 不主动加功能, 等用户点名.
- 注释, commit message 用中文; commit 用 Conventional Commits 前缀 (feat/fix/docs/refactor/chore).

## 别踩的坑

- **`App.body` 里不能读 `@Observable` 状态**, 否则切主题, 语言时会递归崩溃. 菜单命令和菜单栏图标各自放在独立的 `Commands`/`Scene` 结构里读 (见 `RainkeepApp.swift`).
- Swift 6 严格并发: `DownloadStore` 在主线程, 引擎回调要切回主线程再改状态.
- 固定标识, 改了要一起改: bundle id 和宿主名 `com.yafaya.rainkeep`, URL scheme `rainkeep://`, 数据目录 `~/Library/Application Support/Rainkeep/`.
- 扩展 ID `fhfcdggihhigpphnfagldelhdcehnkoa` 由 `browser/chrome/manifest.json` 的 `key` 决定, 宿主清单只放行这个 ID; **不要改 `key`**, 否则已装的扩展连不上.
- 浏览器宿主清单每次启动由 App 重写 (`BrowserHost.install`), 指向当前 `.app` 里的 `RainkeepHost`; 挪了 App 位置重启一次即可.
- 扩展通过设置里的 "连接" 复制到 `~/Library/Application Support/Rainkeep/拾雨扩展.bundle` (`.bundle` 让访达把它当一个文件, 防止用户拖错里面的文件), 浏览器从那里以未打包扩展加载. 1.6 及以前放在 `~/Downloads`, 用户清理下载时会删掉, 扩展就停了; 连接记录不会过期, 所以设置里一直留着 "重新连接".
- 分类学习 (`Categories.swift`): 分层加权投票 + 60 天半衰期, 层级 [json, png] → [path, page, word] → [site, ext]. 添加时按网址特征建议, 下载完按文件内容 (`ContentFingerprint`) 再归一次. **用户手动指定的分类永远不覆盖.**
- 下载结构: `DownloadStore` 管任务增删, 外观, 存盘, 调度和重试在 `DownloadStore+Engine`, 分类在 `DownloadStore+Categories`; 存盘格式在 Core 的 `SavedState`.
- 动态分段: 某段下完就把剩余最多那段对半劈开, `.part.json` 里段数会超过 16. 1.0 读不了这种记录, 降级回 1.0 会从头重下.
- 文件名三个来源, 优先级从高到低: 浏览器给的名字 → 下完后服务器响应头 `Content-Disposition` 给的名字 (只替换从链接猜的名字, `guessedName`) → 链接. 签名下载地址 (GitHub Release, S3, Azure) 的真名藏在 `rscd` / `response-content-disposition` / `b2ContentDisposition` (Civitai 用的 Backblaze B2) 参数里, `+` 是空格; 路径末尾只是一串 ID.
- 更新检测读 GitHub 最新 Release (`UpdateCheck`): 版本号取 tag (去掉开头的 v), 安装包取附件里第一个 `.dmg`. 发版时 tag 必须是 `v<版本>`, 附件必须带 DMG, 否则老用户检测不到新版.
- 用真 App 测试会读写真实的 `~/Library/Application Support/Rainkeep/`, 浏览器宿主清单也会指向刚启动的那个 .app: 测之前先备份 `state.json`, `extension.json`, 测完还原, 再打开 `/Applications` 里的正式版把宿主指回去. 下载相关的改动用真实文件验证, 并核对官方公布的 sha256.
- 下载目录双向同步 (`DownloadStore+Folder`, Core 的 `FolderScan`): 文件夹 = 分类, 文件所在文件夹决定分类; 访达里的改名, 挪动靠内存里的 inode 表认回来; 分类和任务的 inode 也存进 `state.json`, 启动时先填表再扫描, 拾雨没开时的改名, 挪动, 删除也能认出来 (换下载位置时不用旧 inode). 外来文件是 `url == nil` 的已完成任务, 文件没了就从列表删掉. 扫描结果为 nil (目录读不了) 时什么都不动, 别改成当作清空.
- 浏览器 "另存为" 选的文件夹经 `rainkeep://add?directory=` 传来, 网页也能伪造这个链接, 必须过 `Naming.isSafeSaveFolder`. 扩展每次启动由 App 刷新到 Application Support, 浏览器重启后生效.
- BT 下载交给包内的 aria2 (`Contents/Helpers/aria2c`, 子进程 + 本机 JSON-RPC, 随机端口和密钥, `--stop-with-process` 跟着拾雨退出); 普通 HTTP(S) 仍走自己的引擎. 下载中的文件放在下载目录的隐藏文件夹 `.rainkeep-bt/<任务 UUID>/`, FolderScan 跳过它, 下完再挪进分类文件夹; 多文件种子整个文件夹算一个任务. 原 `.torrent` 存在 `Application Support/Rainkeep/Torrents/`.
- aria2 源码打了两个补丁: `aria2-dht-bootstrap.patch` (空 DHT 表要等入口节点应答再查找, 否则冷启动的 magnet 找不到人), `aria2-webseed-failover.patch` (种子里的 HTTP 镜像有一个 404 时改用其他镜像, 否则任务一直不动). 升级 aria2 版本时先查上游修了没有, 修了就删补丁.
- 测 BT 用 `Tests/Probes/BTMagnet/run.sh` (无界面, 实际的 Store + 包内 aria2). 纯 P2P 的种子 (如 Ubuntu) 在 Clash 接管流量时常常连上了 peer 也收不到数据, 先拿独立的 `aria2c` 对照, 再判断是不是拾雨的问题; Debian 种子带 HTTP 镜像, 适合做回归.
- 改图标只改 `assets/AppIcon.svg`, 跑 `./scripts/make-icon.sh` 同时生成 `.icns` 和扩展图标, 产物一起提交.

## 发版

1. 改 `scripts/make-app.sh` 里的 `CFBundleShortVersionString` 和 `CFBundleVersion` (后者每次加一)
2. `./scripts/make-dmg.sh`
3. `gh release create v<版本> dist/Rainkeep-<版本>.dmg --title "拾雨 Rainkeep <版本>" --notes-file <说明>`; 说明按全局 CLAUDE.md "中文文案" 的更新日志格式写, 正文不再重复标题

App 用自签名证书 `Rainkeep` 签名 (2.0 及以前是临时签名, 用户从旧版升级后要重新授权一次 "下载" 文件夹), 没有公证, 别的 Mac 首次打开要在 "隐私与安全性" 里点 "仍要打开". `dist/`, `*.dmg` 已在 `.gitignore`, 不进仓库.

<!-- agent-team:begin -->
## Agent 团队 (临时)

- 当前对话是主 leader, 只拆任务, 验收, 汇报; 副 leader 是 Codex (实现, 审查) 和 Gemini (文案审查), 任务只从 `.team/tasks/` 的任务单来, 报告写到 `.team/reports/`.
- 只做任务单范围内的事, 不扩大范围; 没覆盖的情况写进报告的 "需要 leader 决定的事".
- `CLAUDE.md`, `AGENTS.md`, `GEMINI.md` 只有主 leader 能改.
<!-- agent-team:end -->
