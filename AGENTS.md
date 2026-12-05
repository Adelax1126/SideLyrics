# SideLyrics

macOS 桌面歌词悬浮窗，跟随 QQ 音乐（`com.tencent.QQMusicMac`）当前播放的歌曲显示逐字歌词。独立应用，不修改 QQ 音乐本体。

## 构建与运行

```bash
./Scripts/setup-signing.sh   # 只需一次：在 .signing/（不入库）建自签名身份，让隐私授权不随重建失效
./Scripts/build.sh           # 产出 build/SideLyrics.app（release + helper dylib + 签名）
open build/SideLyrics.app    # 菜单栏出现音符图标；退出也在该菜单里
```

开发自检（debug 二进制，需先 `swift build`）：

```bash
.build/debug/SideLyrics --fetch <歌名> <歌手> [时长秒]   # 打印搜索 + 解密后的歌词
.build/debug/SideLyrics --local <sqlite路径|default> <歌名> <歌手> [时长秒]   # 在 QQ 音乐本机曲库（或测试库）里查 songmid
.build/debug/SideLyrics --snapshot <目录> [歌词.lrc]     # 离屏渲染各布局为 PNG（本机无录屏权限时用它看效果）；README 的图由 docs/demo.lrc 生成
.build/debug/SideLyrics --status                        # 跟随 QQ 音乐 8 秒，打印进度与当前歌词行
```

`--status` 需要 `libnpbridge.dylib` 与可执行文件同目录：
`clang -dynamiclib -fobjc-arc -arch arm64 -arch arm64e -arch x86_64 -framework Foundation Helper/npbridge.m -o .build/debug/libnpbridge.dylib`

## 结构

- `Helper/npbridge.m`：macOS 15.4+ 只有 Apple 签名进程能读 MediaRemote，所以由 `/usr/bin/perl` 加载这个 dylib 代为查询，stdout 输出 JSON 行，stdin 接收 `toggle/next/prev`。perl 是 arm64e，dylib 必须带 arm64e 切片。
- `NowPlayingMonitor.swift`：拉起 helper；`PlaybackClock` 自行推算进度。QQ 音乐只在少数事件上报进度且恒为整秒，不能直接当真值（会慢 0~1 秒），按成因解读：拖动/恢复时的暂停态上报是向下取整（实测 seek 到 1.70 报 1），真值在 `[E, E+1)` 取中点；切歌的 `0` 比播放信号晚到时真位置约 0.12 秒；稳定播放中的上报发生在跨整秒那一刻，真值恰为 E（偶尔 E+1），恢复播放后会来一条；恢复后约 0.12 秒才出声。后四条数据来自 Lyrimuse（`LocalPlaybackSource.swift`）对照 QQ 桌面歌词的实测。
- `QQLocalLibrary.swift`：读 QQ 音乐容器里的 `qqmusic.sqlite`（`SONGS` 表，`K_SONG_RESERVE1` = songmid，`K_SONG_RESERVE12` = 毫秒时长）直接拿当前歌曲的 songmid，省掉搜索和选错版本的风险。需要用户同意访问其他 App 数据或「完全磁盘访问权限」；授权绑定在签名上，所以要用 `setup-signing.sh` 的固定身份构建，否则每次重建都会失效。读不到就静默回退搜索。
- `LyricFetcher.swift` / `QRCDecrypt.swift` / `LyricModel.swift`：本机曲库 → 网页搜索 `client_search_cp` → 网关搜索 `DoSearchForQQMusicDesktop`（按 IP 限流，常回 `request.code 2001`，只能当兜底）→ 联想 `smartbox`；拿到 songmid 后取 QRC 逐字歌词（非标准 3DES + zlib），失败回退 LRC。`QRCDecrypt.swift` 是 WXRIW/QQMusicDecoder（MIT）`DESHelper.cs` / `Decrypter.cs` 的移植，声明见 `THIRD_PARTY_NOTICES.md`；改动这个文件时不要参照 GPL 的实现（如 LDDC），否则项目不能再用 MIT。QQ 的接口会在单个主机上单独下线，所有请求都按主机列表依次尝试。
- `LyricView.swift`：单行 / 双行 / 竖屏三种布局与逐字填色。
- `LyricWindowController.swift` / `Controls.swift`：透明悬浮窗、锁定穿透、悬停工具栏、解锁按钮。窗口无边框且不激活，移动、边缘缩放、屏幕边缘吸附和缩放光标都由 `SnappingDragView` 自己处理：距屏幕可用区域边缘 32 点内开始被拉向边缘，14 点内贴边，松手时 32 点内一律吸附。悬停背景画在一个比歌词窗口四周各大 32 点的子窗口（halo）里，形状由 `DropletShape` 按到边缘的间隙生成（拖动中靠边那一侧整条边向边缘伸出、同时贴上，贴边后该侧两个角变成沿屏幕边缘外翻 28 点的内凹圆角，即水滴贴壁的弯月面）；`--snapshot` 会输出 `droplet-*.png` 供检查形状。后台应用改光标靠私有的 `SetsCursorInBackground` 窗口服务器开关（`dlsym` 取不到就没有光标提示，不影响功能）。
- 设置存 `UserDefaults`（域 `com.adelax.sidelyrics`；debug 二进制是 `SideLyrics`）。

## 约定

- 许可证是 MIT。不要引入或参照 GPL 代码；第三方来源记在 `THIRD_PARTY_NOTICES.md`。
- 签名：`build.sh` 依次使用 `CODESIGN_IDENTITY`、`.signing/` 里的本地身份、ad-hoc。完全磁盘访问授权绑定在签名的指定要求（标识符 + 证书）上，换标识符或换证书都要重新授权。
- 截图里不要出现真实歌曲的歌词，用 `docs/demo.lrc` 这类示例文本。
