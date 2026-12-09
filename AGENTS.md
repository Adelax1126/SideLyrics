# SideLyrics

macOS 桌面歌词悬浮窗，跟随 QQ 音乐（`com.tencent.QQMusicMac`）或网易云音乐（`com.netease.163music`）当前播放的歌曲显示逐字歌词。独立应用，不修改播放器本体。

## 构建与运行

```bash
./Scripts/setup-signing.sh   # 只需一次：在 .signing/（不入库）建自签名身份，让隐私授权不随重建失效
./Scripts/build.sh           # 产出 build/SideLyrics.app（release + helper dylib + 签名）
open build/SideLyrics.app    # 菜单栏出现音符图标；退出也在该菜单里
```

发版：改 `Scripts/Info.plist` 的 `CFBundleShortVersionString`，运行 `./Scripts/package.sh` 得到 `build/SideLyrics-<版本>.dmg`（应用加「应用程序」快捷方式，已签名）和 `.zip`（拒绝打包 ad-hoc 签名的构建），再 `gh release create v<版本> <dmg> <zip>`。签名身份的选择在 `Scripts/signing.sh`，`build.sh` 和 `package.sh` 共用。发布包必须一直用 `.signing/` 里同一个身份签名，否则用户升级后要重新授权完全磁盘访问；`.signing/` 不入库，要另外备份。本机工具链（macOS 27 的命令行工具）没有 x86_64 的 Swift 兼容库，发布包只有 arm64。

开发自检（debug 二进制，需先 `swift build`）：

```bash
.build/debug/SideLyrics --fetch <歌名> <歌手> [时长秒] [qqMusic|netease]   # 打印搜索到并解析后的歌词
.build/debug/SideLyrics --local <sqlite路径|default> <歌名> <歌手> [时长秒]   # 在 QQ 音乐本机曲库（或测试库）里查 songmid
.build/debug/SideLyrics --snapshot <目录> [歌词.lrc]     # 离屏渲染各布局为 PNG（本机无录屏权限时用它看效果）；README 的图由 docs/demo.lrc 生成
.build/debug/SideLyrics --status                        # 跟随当前播放器 8 秒，打印播放器、进度与当前歌词行
```

`--status` 需要 `libnpbridge.dylib` 与可执行文件同目录：
`clang -dynamiclib -fobjc-arc -arch arm64 -arch arm64e -arch x86_64 -framework Foundation Helper/npbridge.m -o .build/debug/libnpbridge.dylib`

## 结构

- `Helper/npbridge.m`：macOS 15.4+ 只有 Apple 签名进程能读 MediaRemote，所以由 `/usr/bin/perl` 加载这个 dylib 代为查询，stdout 输出 JSON 行（`focus` 是系统认定的正在播放进程，`clients` 是每个有播放会话的应用的状态），stdin 接收 `toggle/next/prev [bundle id]`（带 bundle id 时只发给那个应用）。要报告所有会话而不是只看 `focus`：占着 `focus` 的应用退出后，系统不会把它交还给另一个仍在播放的应用。perl 是 arm64e，dylib 必须带 arm64e 切片。下载来的应用即使用户放行了，dylib 仍带 `com.apple.quarantine`，系统会拒绝把它加载进 perl（library load disallowed by system policy），所以 `NowPlayingMonitor` 发现隔离属性时改为加载复制到 `~/Library/Caches/com.adelax.sidelyrics/` 的副本（应用可能被转移到只读位置，不能就地清除属性）。
- `Track.swift`：`Player`（支持的播放器及其上报特性）、`Track`、搜索结果打分。加新播放器从这里开始：加一个 case、一个歌词来源类，并实测它的上报规律。
- `NowPlayingMonitor.swift`：拉起 helper，在支持的播放器的会话里选一个跟随（只有一个在播放就跟它；几个同时播放跟 `focus` 那个；都没在播放就留在原来那个）；`PlaybackClock` 自行推算进度。网易云（3.1.12 实测）上报精确的小数位置和时长，暂停、恢复、拖动都会重发，直接采信；只有切歌的 `0` 比播放信号晚 0.24~0.48 秒才到，真起点在播放信号那一刻；切歌时先发新歌名（时长还是上一首的）、稍后才发新时长，所以同一首会触发两次「换歌」。QQ 音乐只在少数事件上报进度且恒为整秒，不能直接当真值（会慢 0~1 秒），按成因解读：拖动/恢复时的暂停态上报是向下取整（实测 seek 到 1.70 报 1），真值在 `[E, E+1)` 取中点；切歌的 `0` 比播放信号晚到时真位置约 0.12 秒；稳定播放中的上报发生在跨整秒那一刻，真值恰为 E（偶尔 E+1），恢复播放后会来一条；恢复后约 0.12 秒才出声。后四条数据来自 Lyrimuse（`LocalPlaybackSource.swift`）对照 QQ 桌面歌词的实测。
- `QQLocalLibrary.swift`：读 QQ 音乐容器里的 `qqmusic.sqlite`（`SONGS` 表，`K_SONG_RESERVE1` = songmid，`K_SONG_RESERVE12` = 毫秒时长）直接拿当前歌曲的 songmid，省掉搜索和选错版本的风险。需要用户同意访问其他 App 数据或「完全磁盘访问权限」；授权绑定在签名上，所以要用 `setup-signing.sh` 的固定身份构建，否则每次重建都会失效。读不到就静默回退搜索。
- `LyricFetcher.swift`：按 `track.player` 分发到 `QQMusicLyrics` / `NeteaseLyrics`，以及共用的 `JSONClient`。
- `NeteaseLyrics.swift`：先读网易云本机的播放队列（容器里 `Documents/storage/file_storage/webdata/file/playingList`，私人漫游是 `fmPlay`；JSON，含每首歌的 id、整首时长、歌手、专辑；需要完全磁盘访问权限）拿歌曲 id，读不到再用 `/api/search/get` 搜索（时长差超过 3 秒的候选直接丢弃：网易云报的是精确时长，差得多就是另一版本）→ `/api/song/lyric/v1` 取 YRC 逐字歌词，没有则 LRC；都不需要登录。非会员试听片段（30~60 秒）被当成一首独立的短歌上报，位置从 0 起，本机数据里也没有片段起点（只有 `freeTrialPrivilege`）；起点取 `/api/song/enhance/player/url/v1`（带 `Cookie: os=pc`）给匿名客户端的 `freeTrialInfo.start`，目前见到的都是 0；在一个非会员账号上实际听过，歌词对得上，但别的账号拿到的片段仍可能不同。命令行直接跑 debug 二进制没有磁盘权限；要在应用的权限下自检，用 `open -n -W --stdout <文件> build/SideLyrics.app --args --fetch …`。
- `QQMusicLyrics.swift` / `QRCDecrypt.swift` / `LyricModel.swift`：本机曲库 → 网页搜索 `client_search_cp` → 网关搜索 `DoSearchForQQMusicDesktop`（按 IP 限流，常回 `request.code 2001`，只能当兜底）→ 联想 `smartbox`；拿到 songmid 后取 QRC 逐字歌词（非标准 3DES + zlib），失败回退 LRC。`QRCDecrypt.swift` 是 WXRIW/QQMusicDecoder（MIT）`DESHelper.cs` / `Decrypter.cs` 的移植，声明见 `THIRD_PARTY_NOTICES.md`；改动这个文件时不要参照 GPL 的实现（如 LDDC），否则项目不能再用 MIT。QQ 的接口会在单个主机上单独下线，所有请求都按主机列表依次尝试。
- `LyricView.swift`：单行 / 双行 / 竖屏三种布局与逐字填色。
- `LyricWindowController.swift` / `Controls.swift`：透明悬浮窗、锁定穿透、悬停工具栏、解锁按钮。窗口无边框且不激活，移动、边缘缩放、屏幕边缘吸附和缩放光标都由 `SnappingDragView` 自己处理：距屏幕可用区域边缘 32 点内开始被拉向边缘，14 点内贴边，松手时 32 点内一律吸附。悬停背景画在一个比歌词窗口四周各大 32 点的子窗口（halo）里，形状由 `DropletShape` 按到边缘的间隙生成（拖动中靠边那一侧整条边向边缘伸出、同时贴上，贴边后该侧两个角变成沿屏幕边缘外翻 28 点的内凹圆角，即水滴贴壁的弯月面）；`--snapshot` 会输出 `droplet-*.png` 供检查形状。后台应用改光标靠私有的 `SetsCursorInBackground` 窗口服务器开关（`dlsym` 取不到就没有光标提示，不影响功能）。
- 应用图标 `Resources/AppIcon.icns` 由 `swift Scripts/make-icon.swift [预览.png]` 生成（手绘，SF Symbols 的许可不允许用在应用图标里），改图标改这个脚本再重新生成。
- 设置存 `UserDefaults`（域 `com.adelax.sidelyrics`；debug 二进制是 `SideLyrics`）。

## Windows 版（`windows/`）

C# + .NET 8 + WPF 重写，和 Mac 版不共享代码。歌词接口、搜索打分、QRC 解密、YRC/LRC 解析是 Swift 版的逐行移植，改一边时要对照改另一边。构建方法、实测结论和已知限制写在 `windows/README.md`。

```bash
./windows/Scripts/publish.sh     # dist/SideLyrics-<版本>-win-x64.exe 和 -win-arm64.exe（单文件，自带运行时）；本机 SDK 在 ~/.dotnet
dotnet run --project windows/Tests -c Release -- fetch|replay|elog …   # 不依赖 Windows 的部分，在 Mac 上就能跑
```

- 项目设了 `EnableWindowsTargeting`，在 Mac 上就能编译。版本号写在 `windows/SideLyrics/SideLyrics.csproj` 的 `<Version>`。
- 播放信息走 SMTC：`MediaMonitor.cs` 负责轮询，`Follower.cs` 识别曲目并丢掉上一首遗留的时间轴，`PlaybackClock.cs` 推算进度。各播放器的上报规律只来自 `--status` 实测，写在 `PlayerTiming` 里，不要沿用 Mac 版的数字。
  - QQ 音乐（SMTC 应用 ID `Tencent.QQMusic`）约每 0.32 秒上报一次毫秒精度的位置；暂停后播放头还会继续走约 1 秒（淡出）。
  - 网易云（`cloudmusic.exe`）在 SMTC 里的时间轴是空的，进度改读 `%LOCALAPPDATA%\NetEase\CloudMusic\cloudmusic.elog`（`NeteaseElog.cs`）。字节替换表和事件名来自 jx70/dsh-cloudmusic-player（MIT）。
- 测试环境是本机 VMware Fusion 里的 Windows 11 ARM 虚拟机，网络是 NAT，宿主地址 192.168.203.1；播放器在模拟模式下运行。`vmrun` 需要虚拟机密码，不要向用户索要，把 exe 交给用户在虚拟机里运行。诊断命令都支持 `--report <URL>`，能把输出 POST 回宿主上临时开的 HTTP 服务。
- 截图同样只用 `docs/demo.lrc`（`SideLyrics.exe --snapshot <目录> demo.lrc`）。

## 约定

- 许可证是 MIT。不要引入或参照 GPL 代码；第三方来源记在 `THIRD_PARTY_NOTICES.md`。
- 签名：`build.sh` 依次使用 `CODESIGN_IDENTITY`、`.signing/` 里的本地身份、ad-hoc。完全磁盘访问授权绑定在签名的指定要求（标识符 + 证书）上，换标识符或换证书都要重新授权。
- 截图里不要出现真实歌曲的歌词，用 `docs/demo.lrc` 这类示例文本。
