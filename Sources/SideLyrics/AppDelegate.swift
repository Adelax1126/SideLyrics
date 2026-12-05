import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let monitor = NowPlayingMonitor()
    private let fetcher = LyricFetcher()
    private var controller: LyricWindowController!
    private var statusItem: NSStatusItem!
    private var track: Track?
    private var offset = 0.0
    private let idleText = "没有正在播放的歌曲"

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = LyricWindowController()
        controller.lyricView.placeholder = idleText
        controller.lyricView.position = { [unowned self] in monitor.position + offset }
        controller.lyricView.isPlaying = { [unowned self] in monitor.isPlaying }
        controller.onCommand = { [unowned self] in monitor.send($0) }
        controller.onOffset = { [unowned self] in adjustOffset(by: $0) }
        controller.offsetText = { [unowned self] in
            offset == 0 ? "无" : String(format: "%@ %.1f 秒", offset > 0 ? "提前" : "延后", abs(offset))
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: "桌面歌词")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        monitor.onChange = { [unowned self] in playbackChanged() }
        monitor.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }

    private func playbackChanged() {
        controller.setPlaying(monitor.isPlaying)
        guard monitor.track != track else { return }
        track = monitor.track
        offset = 0
        controller.lyricView.lyrics = nil
        guard let track else {
            controller.lyricView.placeholder = idleText
            return
        }
        controller.lyricView.placeholder = track.artist.isEmpty ? track.title : "\(track.title) - \(track.artist)"
        NSLog("SideLyrics: now playing [%@] %@ - %@ (%.1f s)", track.player.rawValue, track.title, track.artist, track.duration)
        Task { @MainActor in
            // The lyric endpoints fail intermittently, so a miss is retried a couple of times.
            for delay: UInt64 in [0, 5, 15] {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                // The song may have changed while waiting or while the request was in flight.
                guard self.track == track else { return }
                let lyrics = await fetcher.fetch(track)
                NSLog("SideLyrics: lyrics for %@: %@", track.title, lyrics.map { "\($0.lines.count) lines" } ?? "none")
                if let lyrics {
                    if self.track == track { controller.lyricView.lyrics = lyrics }
                    return
                }
            }
        }
    }

    private func adjustOffset(by delta: Double) {
        offset += delta
        controller.lyricView.needsDisplay = true
        if abs(offset) < 0.01 {
            offset = 0
            controller.showToast("歌词偏移已还原")
        } else {
            controller.showToast(String(format: "歌词%@ %.1f 秒", offset > 0 ? "提前" : "延后", abs(offset)))
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(ActionItem("显示桌面歌词", checked: controller.isVisible) { [unowned self] in controller.setVisible(!controller.isVisible) })
        menu.addItem(ActionItem("锁定歌词", checked: controller.isLocked) { [unowned self] in controller.setLocked(!controller.isLocked) })
        let modes = NSMenuItem(title: "显示模式", action: nil, keyEquivalent: "")
        modes.submenu = NSMenu()
        controller.modeMenuItems().forEach { modes.submenu?.addItem($0) }
        menu.addItem(modes)
        menu.addItem(.separator())
        menu.addItem(ActionItem("放大") { [unowned self] in controller.zoom(larger: true) })
        menu.addItem(ActionItem("缩小") { [unowned self] in controller.zoom(larger: false) })
        menu.addItem(ActionItem("重置窗口位置") { [unowned self] in controller.resetFrame() })
        menu.addItem(.separator())
        switch fetcher.library.access {
        case .denied:
            // Reading QQ Music's library needs the user's consent; lyrics still work without it.
            menu.addItem(ActionItem("授权读取 QQ 音乐曲库（歌词版本更准）…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            })
        case .readable:
            menu.addHeader("QQ 音乐曲库：已连接")
        case .unknown, .unavailable:
            break
        }
        menu.addItem(ActionItem("退出") { NSApp.terminate(nil) })
    }
}
