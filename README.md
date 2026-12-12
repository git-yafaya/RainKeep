<p align="center">
  <img src="browser/chrome/icons/128.png" width="96" alt="拾雨图标">
</p>

<h1 align="center">拾雨</h1>

<p align="center">
  一个 macOS 下载器: 分段下载, 断点续传, 自动分类, 接管浏览器下载.
</p>

<p align="center">
  <a href="https://github.com/git-yafaya/RainKeep/releases/latest"><img src="https://img.shields.io/github/v/release/git-yafaya/RainKeep?label=%E4%B8%8B%E8%BD%BD" alt="下载"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-lightgrey" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT"></a>
</p>

<p align="center">
  简体中文 · <a href="README_en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/main-zh.png" width="800" alt="拾雨主窗口">
</p>

https://github.com/user-attachments/assets/73f4304a-95b8-45bb-af5c-0368590df9e2

## 特点

- **多线程下载**: 服务器支持时分段下载; 先下完的线程会分担剩余最长的分段
- **断点续传**: 服务器支持分段且能确认文件版本时, 暂停、断网或重启后可以续传. 无法确认版本时从头下载, 避免拼接不同版本的内容. 网络出错自动重试
- **自动分类**: 按类型存入 "下载" 中的子文件夹; 支持自定义分类并学习你的归类习惯, 同为 JSON 的世界书和预设也能区分
- **同步下载文件夹**: 下载位置里的文件都会列出来, 包括不是用拾雨下的; 里面的文件夹就是分类, 在访达里新建, 改名, 删除文件夹或挪动文件, 拾雨实时跟上, 反过来也一样
- **浏览器接管**: 在 Chrome, Edge, Arc, Brave 中点击下载, 会直接交给拾雨
- **多主题**: 跟随系统外观, 另有三套内置主题, 可自定义背景图; 支持中英文界面

## 安装

1. 到 [Releases](https://github.com/git-yafaya/RainKeep/releases/latest) 下载 `Rainkeep-<版本>.dmg`
2. 打开后把 "拾雨" 拖进 "应用程序"
3. 首次打开若被系统拦截 (应用暂未经过 Apple 公证), 请前往 "系统设置 → 隐私与安全性" 点击 "仍要打开"

## 使用

- ⌘N 或工具栏 `+`: 粘贴链接 (每行一个), ⌘Enter 开始; 也可以把链接直接拖进窗口
- BT 下载可以粘贴磁力链接，或用拾雨打开 `.torrent` 文件。任务行会显示获取种子信息、校验文件和寻找下载源等状态。显示的连接数包括正在握手的连接和 HTTP 镜像。
- 鼠标移到任务上: 暂停, 继续, 重试, 删除. 删除前会确认, 已下完的文件移到废纸篓; 只想清掉记录就右键 "从列表移除" (文件还在下载位置里的任务没有这一项)
- 在浏览器 "另存为" 里选了别的文件夹, 拾雨就存到那里
- 侧栏底部 "新建分类", 右键分类可建子分类 (最多三级); 把任务拖到分类上即可归类. 同类文件手动归过两三次, 之后就会自动归类
- 菜单栏图标随时显示下载进度; 开启后关闭窗口, 下载仍会继续
- ⌘,: 设置 (下载位置, 同时下载数, 主题, 字号, 背景图, 语言等)
- 顶栏天气图标: 启动时自动检查更新, 下雨表示有新版, 点它即可下载新版安装包; 也可以在设置 → "更新检测" 中手动检查

## 接管浏览器下载

1. 设置 → 接管浏览器下载 → 连接: 拾雨会准备好扩展, 并打开访达和浏览器扩展页
2. 在扩展页右上角打开 "开发者模式", 把 "拾雨扩展" 整个拖进去
3. 设置中显示 "已连接" 即代表成功. 浏览器下载没有交给拾雨时, 点 "重新连接" 再拖一次

想了解扩展怎么工作, 连不上怎么排查, 见 [扩展说明](browser/chrome/README.md).

## 从源码构建

需要 Apple Silicon, macOS 14+ 和 Xcode. 首次打包会联网下载并编译 aria2 1.37.0 (BT 下载用), 之后复用 `.build/aria2/`. 钥匙串里有名为 `Rainkeep` 的代码签名证书时用它签名, 没有则用临时签名.

```bash
./scripts/make-app.sh && open .build/Rainkeep.app   # 调试版 App
./scripts/make-dmg.sh                                # release 版 DMG, 产物在 dist/
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
node --test Tests/Probes/BrowserTakeover.test.js      # 可选，模拟浏览器接管和失败恢复
```

打包后，可在本机用回环网络验证 DHT 引导和 BT 握手超时。两项测试都使用临时目录，不需要启动 App。

```bash
/usr/bin/python3 -I Tests/Probes/BTMagnet/dht_bootstrap.py .build/Rainkeep.app/Contents/Helpers/aria2c
/usr/bin/python3 -I Tests/Probes/BTMagnet/handshake_timeout.py .build/Rainkeep.app/Contents/Helpers/aria2c
```

代码结构:

- [下载引擎与分类逻辑](Sources/RainkeepCore): 不依赖界面, `swift test` 也覆盖任务列表和下载目录同步
- [界面](Sources/Rainkeep): SwiftUI
- [浏览器宿主](Sources/RainkeepHost) 和 [扩展](browser/chrome): 接管浏览器下载
- [界面原型](prototype/index.html) 和 [界面规则](docs/UI.md): 改界面先看这两个

## 许可证

[MIT](LICENSE) © 2026 yafaya

App 内附带的 [aria2](https://github.com/aria2/aria2) 以 GPLv2 发布, 许可证和源码地址在 App 包的 `Contents/Resources/aria2/` 中.
