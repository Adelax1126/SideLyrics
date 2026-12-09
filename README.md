# SideLyrics 贴边歌词

macOS 上的桌面歌词悬浮窗：跟随 QQ 音乐或网易云音乐 Mac 版当前播放的歌曲，逐字高亮显示歌词。背景透明，可以贴在屏幕一侧，锁定后鼠标穿透。

A transparent, click-through desktop lyrics overlay for macOS that follows QQ Music or NetEase Cloud Music for Mac with word-by-word highlighting.

> 非官方项目，与腾讯、网易及其音乐产品没有任何关系。见文末[免责声明](#免责声明)。

Windows 版在 [`windows/`](windows/README.md) 目录，单独用 C# + WPF 写成，构建方法和实测结论见那里的 README。

| 竖屏（浅色背景上） | 竖屏（深色背景上） |
|---|---|
| ![竖屏模式，深色文字](docs/vertical-light.png) | ![竖屏模式，浅色文字](docs/vertical-dark.png) |

双行模式：

![双行模式](docs/double.png)

以上图片是程序离屏渲染的效果图，歌词为示例文本（`docs/demo.lrc`），底色只是用来代替桌面。

## 功能

- 三种显示模式：单行、双行、竖屏（多行滚动，当前行加粗逐字变色，上下行渐隐）。
- 背景完全透明；鼠标悬停时才显示背景和工具栏。
- 锁定后鼠标穿透，悬停出现「解锁」按钮。
- 拖动移动，拖边缘或角缩放；靠近屏幕边缘会被吸附，背景像水滴一样和边缘融合。
- 工具栏：上一首、播放/暂停、下一首、设置、锁定、关闭。设置里可以切换模式、调字号、调歌词偏移、换高亮色和文字颜色。
- 菜单栏图标：显示/隐藏、锁定、切换模式、退出。
- 支持 QQ 音乐和网易云音乐：哪个在播放就跟随哪个，歌词从对应平台获取。
- 优先使用平台的逐字歌词，没有逐字数据时回退到逐行歌词。

## 环境要求

- macOS 12 或更高，Apple Silicon。目前只在 macOS 27 上实际运行和测试过。
- QQ 音乐 Mac 版（`com.tencent.QQMusicMac`）或网易云音乐 Mac 版（`com.netease.163music`，在 3.1.12 上测试）。

## 下载安装

1. 从 [Releases](https://github.com/Adelax1126/SideLyrics/releases) 下载最新的 `SideLyrics-<版本>.dmg`，打开后把 `SideLyrics.app` 拖到旁边的「应用程序」文件夹上。也可以下载 `.zip`，解压后自己把应用拖进「应用程序」。
2. 应用没有经过 Apple 公证，第一次打开会提示无法验证开发者。点「完成」，然后到 系统设置 → 隐私与安全性，在页面下方找到 SideLyrics 点「仍要打开」。也可以在终端里去掉下载标记后直接打开：

   ```bash
   xattr -dr com.apple.quarantine /Applications/SideLyrics.app
   ```

发布包每个版本都用同一个证书签名，升级时把新版本覆盖旧版本即可，已经给的权限（见下文「权限」）会保留。

## 从源码构建

需要 Xcode 命令行工具（`xcode-select --install`）。

```bash
./Scripts/setup-signing.sh   # 可选，只需一次：创建本地签名身份（见下文「权限」）
./Scripts/build.sh           # 生成 build/SideLyrics.app
open build/SideLyrics.app
```

启动后菜单栏会出现一个音符图标，应用不显示在 Dock 里，退出也在这个菜单中。记得在播放器里关掉它自带的桌面歌词，否则两个会同时显示。

## 权限

应用不需要任何权限就能工作。有一项可选权限能让歌词更准：

- **完全磁盘访问权限**（系统设置 → 隐私与安全性）：用于读取播放器自己存在本机的数据（QQ 音乐的曲库、网易云音乐的播放队列），直接拿到当前歌曲的 ID，不必搜索，也就不会配到 Live、Remix 等其他版本的歌词。不授权时改用歌名、歌手、时长在线搜索匹配。

macOS 把这类授权绑定在应用的签名上。默认的临时签名每次构建都不同，授权会在重新构建后失效。先运行一次 `./Scripts/setup-signing.sh`，它会在项目目录的 `.signing/` 下（已被 Git 忽略，不动你的登录钥匙串）创建一个自签名身份，之后每次构建的签名一致，授权就能保留。如果你有 Apple 的 Developer ID，可以用 `CODESIGN_IDENTITY="..." ./Scripts/build.sh`。

## 工作原理

- **播放信息**：通过系统的「正在播放」服务（MediaRemote）读取歌名、歌手和进度。macOS 15.4 起只有 Apple 签名的进程能读它，所以由系统自带的 `/usr/bin/perl` 加载一个小的辅助库代为查询。
- **进度**：播放器只在切歌、拖动、暂停恢复等时刻上报进度，应用自己维护一个时钟。QQ 音乐上报的进度向下取整到整秒，需要按每种上报的成因修正；网易云上报的是精确值，只有切歌时的起点要修正。
- **歌词（QQ 音乐）**：优先从 QQ 音乐本机曲库取歌曲 ID，否则在线搜索；然后取 QRC 逐字歌词并解密，失败时回退到 LRC。
- **歌词（网易云）**：优先从网易云本机的播放队列取歌曲 ID，否则按歌名、歌手、专辑、时长在线搜索；然后取 YRC 逐字歌词，没有时回退到 LRC。不需要登录。

## 已知限制

- 只支持 QQ 音乐和网易云音乐的 Mac 版。
- QQ 音乐：拖动进度条后，歌词可能有最多约 0.5 秒的偏差；暂停再播放一次即可对齐，也可以在设置里手动调偏移。
- 网易云音乐：非会员播放会员歌曲时只有一段试听片段，播放器不告知这一段在整首歌里的位置。应用按网易云服务器给匿名客户端的片段位置来对齐（目前见到的都是从歌曲开头截取）；如果你账号拿到的片段不同，这类歌的歌词会对不上。
- 歌词接口都是各平台的非官方接口，可能随时失效或被限流。
- 用到了几处系统私有接口（MediaRemote、后台应用设置鼠标光标），未来的 macOS 版本可能让它们失效；因此也无法上架 Mac App Store。
- 发布包只有 Apple Silicon 版本，没有经过 Apple 公证（见「下载安装」）。Intel Mac 需要自己从源码构建。

## 免责声明

- 本项目是个人作品，与腾讯、网易及 QQ 音乐、网易云音乐没有隶属、合作或授权关系；这些名称是其各自权利人的商标。
- 歌词及歌曲信息的版权属于各自的权利人。本项目只在本机实时获取并显示，不存储、不分发歌词。
- 请仅在符合当地法律和相关服务条款的前提下使用，风险自负。

## 致谢与许可

- 歌词解密移植自 [WXRIW/QQMusicDecoder](https://github.com/WXRIW/QQMusicDecoder)（MIT）。
- Windows 版读取网易云事件日志的方法来自 [jx70/dsh-cloudmusic-player](https://github.com/jx70/dsh-cloudmusic-player)（MIT）。
- QQ 音乐和网易云音乐上报进度的规律、QQ 音乐本机曲库的结构，参考了 [Lyrimuse](https://github.com/Yudaotor/lyrimuse) 公开的实测结论。
- 借 `/usr/bin/perl` 读取 MediaRemote 的思路来自 [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)。

详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。本项目以 [MIT 许可证](LICENSE)发布。
