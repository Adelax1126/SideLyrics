# SideLyrics for Windows

SideLyrics 的 Windows 版：跟随 QQ 音乐或网易云音乐 Windows 客户端当前播放的歌曲，在透明、置顶、可锁定鼠标穿透的悬浮窗里逐字显示歌词，带托盘图标。功能与 Mac 版对齐，但不是由 Mac 版直接构建出来的，而是用 C# + .NET 8 + WPF 重写的。歌词接口、搜索打分、QRC 解密和 YRC/LRC 解析是从 Swift 移植过来的；读取播放信息和界面是另写的。

> 非官方项目，与腾讯、网易及其音乐产品没有任何关系。免责声明见[仓库首页](../README.md#免责声明)。

| 竖屏 | 双行 |
|---|---|
| ![竖屏模式](docs/vertical.png) | ![双行模式](docs/double.png) |

以上是 Windows 版 `--snapshot` 离屏渲染的效果图：歌词是示例文本（`../docs/demo.lrc`），底色只是代替桌面。

## 运行

- Windows 10 2004（19041）或更高。目前只在 Windows 11 ARM 虚拟机（build 26300）上实际运行过；x64 版是在这台虚拟机上通过模拟运行验证的。
- 发布包是单个 exe，自带 .NET 运行时，不需要另外安装：x64 电脑用 `SideLyrics-<版本>-win-x64.exe`，ARM 电脑用 `-win-arm64.exe`。
- exe 没有代码签名，第一次运行时 SmartScreen 会拦截：点「更多信息」→「仍要运行」。
- 启动后，托盘里会出现图标，屏幕右侧会出现竖屏歌词窗口。左键单击托盘图标可以显示或隐藏歌词，右键打开菜单（锁定、显示模式、字号、重置位置、退出）。记得关掉播放器自带的桌面歌词，否则两个会同时显示。
- 设置保存在 `%LOCALAPPDATA%\SideLyrics\settings.json`，日志保存在同目录的 `log.txt`。

窗口操作：

- 鼠标悬停时出现背景和工具栏：上一首、播放/暂停、下一首、设置、锁定、关闭。
- 设置菜单可以切换单行、双行、竖屏，调字号，调歌词偏移（每次 0.5 秒），换高亮色和文字颜色。在窗口上右键也能打开这个菜单。
- 拖动窗口任意处可以移动；拖边缘可以缩放（竖屏四边都可以，单行和双行只能调宽度）。离屏幕边缘 32 点以内会被吸过去，14 点以内直接贴边。
- 锁定后鼠标穿透；悬停时窗口顶部出现「解锁」按钮。

## 构建

需要 .NET 8 SDK。项目设置了 `EnableWindowsTargeting`，在 macOS 或 Linux 上也能编出 Windows exe：

```bash
./Scripts/publish.sh        # 产出 dist/SideLyrics-<版本>-win-x64.exe 和 -win-arm64.exe
```

在 Windows 上也可以直接运行：

```powershell
dotnet publish SideLyrics -c Release -r win-x64 -o dist\win-x64
```

- 版本号在 `SideLyrics/SideLyrics.csproj` 的 `<Version>`。
- 应用图标由 `./Scripts/make-ico.sh` 用 Mac 版的 `Resources/AppIcon.icns` 生成，需要在 macOS 上运行。

不依赖 Windows 的部分（歌词接口、QRC、解析器、进度时钟、网易云日志解析）放在 `Tests/` 里，任何系统都能跑：

```bash
dotnet run --project Tests -c Release -- fetch <歌名> <歌手> [时长秒] [QQMusic|Netease]   # 搜歌并打印解析后的歌词
dotnet run --project Tests -c Release -- replay <status 记录>     # 把一次 --status 记录回放进进度时钟，打印时钟与播放器下一次上报的误差
dotnet run --project Tests -c Release -- elog                     # 网易云日志解析的自检
```

## 开发自检命令

下面这些命令都由 exe 自己执行，输出写到当前目录的文件里。加上 `--report <URL>` 时，还会把输出 POST 到这个地址（开发时用来把虚拟机里的结果传回来）：

```powershell
SideLyrics.exe --status [秒数]                     # 打印每个 SMTC 会话的应用 ID、歌名、状态、时间轴的每一次变化，以及与上一次上报外推值的差 Δ
SideLyrics.exe --elog [秒数]                       # 跟随网易云的事件日志，打印每个播放事件和由此得到的进度
SideLyrics.exe --fetch <歌名> <歌手> [时长] [QQMusic|Netease]
SideLyrics.exe --snapshot <目录> [歌词.lrc]          # 离屏渲染各种布局为 PNG；用 ../docs/demo.lrc，不要用真实歌词
```

`--status` 输出到 `SideLyrics-status.txt`，`--elog` 输出到 `SideLyrics-elog.txt`。

## 播放信息从哪来（实测结论）

Windows 上读取播放信息用 SMTC（`Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager`）。两个播放器的上报差别很大，下面的规则都是在虚拟机里用 `--status` 实测得到的，没有沿用 Mac 版的数字。测试环境：QQ 音乐是 `C:\Program Files (x86)\Tencent\QQMusic` 里的 x86 版，网易云音乐 3.x 装在 `C:\Program Files\NetEase\CloudMusic`，两者都在 Windows 11 ARM 上以模拟方式运行。两个客户端的具体版本号没有记录。

**QQ 音乐**（SMTC 应用 ID `Tencent.QQMusic`）会上报完整的时间轴，进度规则在 `PlaybackClock.cs` 的 `PlayerTiming.QQMusic`：

- 播放中约每 0.32 秒上报一次，位置精确到毫秒，`LastUpdatedTime` 就是上报时刻（我们约 0.02 秒后就能看到）。相对一条直线的抖动约 0.03 秒（标准差）。偶尔会把上一个位置带着新时间再发一次，这种重复会被忽略。时钟每次只朝新上报修正 35%，用来平滑抖动。回放两次记录的结果：时钟与下一次上报的误差 RMS 为 0.023 秒，直接用上一次上报是 0.029 秒。
- 暂停：状态先变成 Paused，之后最终停下的位置比暂停那一刻多约 1 秒（四次实测在 0.93～1.02 秒之间），继续播放也从这个位置接着走，说明有 1 秒淡出、期间播放头还在走。所以时钟在暂停后会再走 1 秒。淡出期间可能先报一个还没到终点的位置，这个会被忽略。
- 继续播放：播放头比播放信号晚约 0.06 秒开始走。
- 切歌：顺序是 Stopped → Changing → 新歌名（时间轴仍是上一首的）→ Playing（还带着上一首的位置），约 1.1 秒后才报新歌的位置和时长。新歌实际在 Playing 信号之后约 0.05 秒开始。有时会先出现一个中间歌名，再变成真正的新歌。为此，上一首遗留的时间轴会被识别出来丢掉，新歌从 0 开始计时，取歌词也会等新歌的时长到了再搜。

**网易云音乐**（SMTC 应用 ID `cloudmusic.exe`）只上报歌名、歌手和播放/暂停：时间轴永远是位置 0、时长 0、更新时间 1970 年，拖动进度也没有任何通知，专辑字段为空。所以进度改从它自己的事件日志 `%LOCALAPPDATA%\NetEase\CloudMusic\cloudmusic.elog` 读取（`NeteaseElog.cs`）：

- 这个文件是普通文本，每个字节经过一张固定的替换表处理（不是加密）。每行带一个毫秒级的开机计时值，事件时间按 `现在 − (TickCount64 − 计时值)` 换算。这个思路、替换表和事件名来自 [jx70/dsh-cloudmusic-player](https://github.com/jx70/dsh-cloudmusic-player)（MIT），代码是独立实现的。
- 用到的事件：`playOneTrackInPlayingList`（选中歌曲，带 id、歌名、时长）、`native播放资源load完成，开始播放`（真正开始，进度从 0 起算）、`native播放state` 1/2（播放/暂停）、`setPlayingPosition`（拖动，单位秒）、`onPlayEnd handle reason` 且 `"reason":"end"`（播放完毕）。`"reason":"call"` 表示上一首被切走，而且是在新歌已经选中之后才写入的，所以忽略。
- 实测：日志写入后约 0.06 秒内就能读到；从中间继续播放、拖动、暂停、继续、下一首都能跟上（已在虚拟机里确认）。日志里的歌名与 SMTC 的歌名一致时才采用日志；读不到日志时退回只靠播放/暂停计时。
- 另外排查过但走不通的办法：网易云窗口（`OrpheusBrowserHost`）对 UI Automation 只暴露 6 个元素，读不到进度条；它每 5～6 秒会往 Local Storage 写一条 `lastPlaying`，但内容是加密的。读进程内存可以拿到进度（有开源项目这样做），但侵入性更强，客户端一更新就可能失效，所以没有采用。

## 已知限制

- 只在一台 Windows 11 ARM 虚拟机上测试过。播放器在模拟模式下运行，没有在真实的 x64 电脑、多显示器或混合 DPI 环境下测试过。
- 网易云的进度依赖 `cloudmusic.elog` 的格式，只在 3.x 上验证过。以后的客户端如果改了替换表或事件名，就会退回只靠播放/暂停计时：中途开始播放和拖动进度都跟不上，只能靠设置里的歌词偏移手动校正。
- QQ 音乐的「暂停后淡出 1 秒」是从上报推断出来的，与继续播放后的进度吻合，但没有对照实际声音测量过。如果在 QQ 音乐里关掉了淡入淡出，暂停后歌词可能多走 1 秒，再次播放时会自动对齐。
- 没有像 Mac 版那样读 QQ 音乐的本机曲库，QQ 音乐的歌一律在线搜索匹配，偶尔可能匹配到 Live 等其他版本。
- 网易云非会员试听片段的处理与 Mac 版相同，片段位置取自匿名客户端，详见[仓库首页](../README.md#已知限制)。
- 贴边吸附没有 Mac 版那种水滴形状的背景，只有普通的圆角背景。
- exe 没有代码签名，约 70 MB（自带 .NET 运行时和 WPF）。
- 歌词接口都是各平台的非官方接口，可能随时失效或被限流。
