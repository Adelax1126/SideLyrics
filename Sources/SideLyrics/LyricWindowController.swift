import AppKit

/// The desktop lyric overlay: a transparent panel that is click-through while locked and shows
/// a toolbar (playback, zoom, layout, colours, offset, lock, close) on hover while unlocked.
final class LyricWindowController: NSObject, NSWindowDelegate {
    let lyricView = LyricView()
    var onCommand: ((String) -> Void)?
    var onOffset: ((Double) -> Void)?
    /// Current lyric offset, as shown in the settings menu.
    var offsetText: () -> String = { "0" }

    private let settings = Settings.shared
    let panel: OverlayPanel
    let unlockPanel: OverlayPanel
    /// The hover background lives in its own window, a margin larger than the panel, so that
    /// its liquid neck can reach across the gap to a screen edge.
    private let halo: OverlayPanel
    private let haloView = DropletView(frame: .zero)
    private let dragView = SnappingDragView(frame: .zero)
    private let toolbar = NSView()
    private let toast = NSTextField(labelWithString: "")
    private var playButton: OverlayButton!
    private var settingsButton: OverlayButton!
    private var chromeVisible = false
    private var menuOpen = false
    private var toastGeneration = 0

    private let stripHeight: CGFloat = 36
    private let bottomPadding: CGFloat = 8
    private let fontRange: ClosedRange<CGFloat> = 14...40
    private let fontStep: CGFloat = 2

    var isVisible: Bool { panel.isVisible }
    var isLocked: Bool { settings.locked }
    var mode: DisplayMode { settings.mode }

    override init() {
        panel = OverlayPanel(frame: NSRect(x: 0, y: 0, width: 400, height: 500))
        unlockPanel = OverlayPanel(frame: NSRect(x: 0, y: 0, width: 78, height: 28))
        halo = OverlayPanel(frame: NSRect(x: 0, y: 0, width: 480, height: 580))
        super.init()
        buildContent()
        buildUnlockPanel()

        lyricView.mode = settings.mode
        lyricView.fontSize = min(max(settings.fontSize, fontRange.lowerBound), fontRange.upperBound)
        applyColors()
        applySizing()
        panel.setFrame(restoredFrame(vertical: settings.mode.isVertical), display: false)
        applySizing()
        panel.ignoresMouseEvents = settings.locked
        panel.delegate = self

        halo.contentView = haloView
        halo.ignoresMouseEvents = true
        halo.alphaValue = 0
        panel.addChildWindow(halo, ordered: .below)
        dragView.onInteractionChange = { [weak self] in self?.updateHalo() }
        updateHalo()

        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.updateHover() }
        RunLoop.main.add(timer, forMode: .common)
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                                                            object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.applyColors() }
        }
        if settings.visible { panel.orderFrontRegardless() }
    }

    // MARK: - Construction

    private func buildContent() {
        let root = dragView
        root.frame = panel.contentLayoutRect
        panel.contentView = root

        lyricView.frame = NSRect(x: 0, y: bottomPadding, width: root.bounds.width, height: root.bounds.height - stripHeight - bottomPadding)
        lyricView.autoresizingMask = [.width, .height]
        root.addSubview(lyricView)

        playButton = OverlayButton(symbol: "play.fill", tip: "播放 / 暂停") { [weak self] in self?.onCommand?("toggle") }
        settingsButton = OverlayButton(symbol: "gearshape.fill", tip: "设置：显示模式、字号、颜色、歌词偏移") { [weak self] in self?.showSettingsMenu() }
        let buttons: [NSView] = [
            OverlayButton(symbol: "backward.fill", tip: "上一首") { [weak self] in self?.onCommand?("prev") },
            playButton,
            OverlayButton(symbol: "forward.fill", tip: "下一首") { [weak self] in self?.onCommand?("next") },
            settingsButton,
            OverlayButton(symbol: "lock.fill", tip: "锁定歌词（鼠标穿透）") { [weak self] in self?.setLocked(true) },
            OverlayButton(symbol: "xmark", tip: "关闭桌面歌词") { [weak self] in self?.setVisible(false) },
        ]
        let stack = NSStackView(views: buttons)
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)
        let size = stack.fittingSize
        stack.frame = NSRect(origin: .zero, size: size)
        toolbar.frame = NSRect(x: (root.bounds.width - size.width) / 2, y: root.bounds.height - size.height - 4, width: size.width, height: size.height)
        toolbar.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = size.height / 2
        toolbar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        toolbar.alphaValue = 0
        toolbar.addSubview(stack)
        root.addSubview(toolbar)

        toast.font = .systemFont(ofSize: 12, weight: .medium)
        toast.textColor = .white
        toast.alignment = .center
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 9
        toast.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        toast.alphaValue = 0
        toast.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        root.addSubview(toast)
    }

    private func buildUnlockPanel() {
        let button = OverlayButton(symbol: "lock.fill", title: "解锁", tip: "解锁歌词") { [weak self] in self?.setLocked(false) }
        button.frame = NSRect(origin: .zero, size: unlockPanel.frame.size)
        button.layer?.cornerRadius = 14
        let container = NSView(frame: button.frame)
        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.backgroundColor = NSColor(white: 0.4, alpha: 0.85).cgColor
        container.addSubview(button)
        unlockPanel.contentView = container
        unlockPanel.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
    }

    // MARK: - State

    func setPlaying(_ playing: Bool) {
        playButton.setSymbol(playing ? "pause.fill" : "play.fill")
        lyricView.needsDisplay = true
    }

    func setVisible(_ visible: Bool) {
        settings.visible = visible
        if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil); unlockPanel.orderOut(nil) }
    }

    func setLocked(_ locked: Bool) {
        settings.locked = locked
        panel.ignoresMouseEvents = locked
        updateHover()
    }

    func setMode(_ mode: DisplayMode) {
        let old = settings.mode
        guard mode != old else { return }
        saveFrame()
        settings.mode = mode
        lyricView.mode = mode
        if old.isVertical != mode.isVertical {
            applySizing(adjustFrame: false)
            panel.setFrame(restoredFrame(vertical: mode.isVertical), display: true)
        }
        applySizing()
        saveFrame()
    }

    /// Changes the font size only; the window keeps its size (the single / double line
    /// layouts just follow the new line height).
    func zoom(larger: Bool) {
        let old = lyricView.fontSize
        let new = min(max(old + (larger ? fontStep : -fontStep), fontRange.lowerBound), fontRange.upperBound)
        guard new != old else {
            showToast(larger ? "已是最大字号" : "已是最小字号")
            return
        }
        settings.fontSize = new
        lyricView.fontSize = new
        applySizing()
        panel.setFrame(onScreen(panel.frame), display: true)
        saveFrame()
        showToast("字号 \(Int(new))")
    }

    func resetFrame() {
        panel.setFrame(defaultFrame(vertical: mode.isVertical), display: true)
        applySizing()
        saveFrame()
    }

    func applyColors() {
        let systemIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let light = settings.tone == .light || (settings.tone == .auto && systemIsDark)
        lyricView.highlightColor = NSColor(hex: settings.highlightHex)
        lyricView.textColor = light ? NSColor(white: 0.97, alpha: 1) : NSColor(white: 0.11, alpha: 1)
        // The tone is picked for an expected backdrop, but the window can end up over anything
        // (a dark editor on a light system); the contrasting outline keeps the text sharp there.
        lyricView.outlineColor = light ? NSColor.black.withAlphaComponent(0.7) : NSColor.white.withAlphaComponent(0.85)
        lyricView.shadowColor = light ? NSColor.black.withAlphaComponent(0.35) : .clear
        // Opaque enough to show the window's extent on any backdrop, with an outline on top.
        haloView.setColors(fill: light ? NSColor.black.withAlphaComponent(0.6) : NSColor.white.withAlphaComponent(0.88),
                           stroke: light ? NSColor.white.withAlphaComponent(0.3) : NSColor.black.withAlphaComponent(0.25))
    }

    func showToast(_ text: String) {
        guard let root = panel.contentView else { return }
        toast.stringValue = text
        toast.sizeToFit()
        let size = NSSize(width: toast.frame.width + 16, height: 18)
        toast.frame = NSRect(x: (root.bounds.width - size.width) / 2, y: 6, width: size.width, height: size.height)
        toast.alphaValue = 1
        toastGeneration += 1
        let generation = toastGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.toastGeneration == generation else { return }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; self.toast.animator().alphaValue = 0 }
        }
    }

    // MARK: - Menus

    func modeMenuItems() -> [NSMenuItem] {
        DisplayMode.allCases.map { mode in
            ActionItem(mode.title, checked: mode == settings.mode) { [weak self] in self?.setMode(mode) }
        }
    }

    private func showSettingsMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addHeader("显示模式")
        modeMenuItems().forEach(menu.addItem)
        menu.addItem(.separator())
        // Steppers stay open while clicked, unlike ordinary items.
        menu.addItem(StepperMenuRow.item(title: "字号", value: { [weak self] in "\(Int(self?.lyricView.fontSize ?? 0))" },
                                         step: { [weak self] in self?.zoom(larger: $0) }))
        menu.addItem(StepperMenuRow.item(title: "歌词偏移", value: { [weak self] in self?.offsetText() ?? "" },
                                         step: { [weak self] in self?.onOffset?($0 ? 0.5 : -0.5) }))
        menu.addItem(.separator())

        let highlight = NSMenuItem(title: "高亮颜色", action: nil, keyEquivalent: "")
        highlight.submenu = NSMenu()
        for preset in Settings.highlights {
            let item = ActionItem(preset.name, checked: preset.hex == settings.highlightHex) { [weak self] in
                self?.settings.highlightHex = preset.hex
                self?.applyColors()
            }
            let color = NSColor(hex: preset.hex)
            item.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
            highlight.submenu?.addItem(item)
        }
        menu.addItem(highlight)

        let tone = NSMenuItem(title: "文字颜色", action: nil, keyEquivalent: "")
        tone.submenu = NSMenu()
        for option in TextTone.allCases {
            tone.submenu?.addItem(ActionItem(option.title, checked: option == settings.tone) { [weak self] in
                self?.settings.tone = option
                self?.applyColors()
            })
        }
        menu.addItem(tone)
        menu.addItem(.separator())
        menu.addItem(ActionItem("重置窗口位置") { [weak self] in self?.resetFrame() })
        popUp(menu, from: settingsButton)
    }

    private func popUp(_ menu: NSMenu, from view: NSView) {
        menuOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 6 : -6), in: view)
        menuOpen = false
    }

    // MARK: - Hover

    /// The panel ignores the mouse while locked, so hover is polled instead of tracked.
    private func updateHover() {
        let inside = panel.isVisible && panel.frame.contains(NSEvent.mouseLocation)
        let showUnlock = inside && settings.locked
        if showUnlock != unlockPanel.isVisible {
            if showUnlock {
                unlockPanel.setFrameOrigin(NSPoint(x: panel.frame.midX - unlockPanel.frame.width / 2,
                                                   y: panel.frame.maxY - unlockPanel.frame.height - 4))
                unlockPanel.orderFrontRegardless()
            } else {
                unlockPanel.orderOut(nil)
            }
        }
        if settings.locked {
            setChromeVisible(false)
        } else {
            // Keep the chrome while dragging / resizing, when the pointer can outrun the frame.
            setChromeVisible(inside || menuOpen || (chromeVisible && NSEvent.pressedMouseButtons & 1 != 0))
        }
    }

    private func setChromeVisible(_ visible: Bool) {
        guard visible != chromeVisible else { return }
        chromeVisible = visible
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            halo.animator().alphaValue = visible ? 1 : 0
            toolbar.animator().alphaValue = visible ? 1 : 0
        }
    }

    /// Reshapes the hover background for the panel's distance to the screen edges: merged
    /// with an edge it touches, and stretching out to a near one while it is being moved.
    private func updateHalo() {
        let frame = panel.frame, reach = SnappingDragView.reach
        let haloFrame = frame.insetBy(dx: -reach, dy: -reach)
        if halo.frame != haloFrame { halo.setFrame(haloFrame, display: false) }
        var gaps = DropletShape.Gaps()
        let interacting = dragView.isInteracting
        if let bounds = (interacting ? dragView.attractionBounds : nil) ?? panel.screen?.visibleFrame {
            func gap(_ distance: CGFloat) -> CGFloat? { distance < reach ? max(distance, 0) : nil }
            gaps.left = gap(frame.minX - bounds.minX)
            gaps.right = gap(bounds.maxX - frame.maxX)
            gaps.bottom = gap(frame.minY - bounds.minY)
            gaps.top = gap(bounds.maxY - frame.maxY)
        }
        haloView.frame = NSRect(origin: .zero, size: haloFrame.size)
        haloView.setPath(DropletShape.path(body: NSRect(x: reach, y: reach, width: frame.width, height: frame.height),
                                           gaps: gaps, stretching: interacting, radius: 12, reach: reach))
    }

    // MARK: - Geometry

    private var minimumWidth: CGFloat { toolbar.frame.width + 16 }
    private var horizontalHeight: CGFloat { stripHeight + lyricView.horizontalContentHeight(for: mode) + bottomPadding }

    /// Vertical mode resizes freely; the horizontal modes have a height fixed by the font.
    private func applySizing(adjustFrame: Bool = true) {
        if mode.isVertical {
            panel.minSize = NSSize(width: minimumWidth, height: 240)
            panel.maxSize = NSSize(width: 4000, height: 4000)
        } else {
            let height = horizontalHeight
            panel.minSize = NSSize(width: minimumWidth, height: height)
            panel.maxSize = NSSize(width: 10000, height: height)
            var frame = panel.frame
            if adjustFrame, frame.height != height {
                frame.origin.y = frame.maxY - height
                frame.size.height = height
                panel.setFrame(frame, display: true)
            }
        }
    }

    private func defaultFrame(vertical: Bool) -> NSRect {
        let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        if vertical {
            let size = NSSize(width: 400, height: min(600, screen.height - 80))
            return NSRect(x: screen.maxX - size.width, y: screen.midY - size.height / 2, width: size.width, height: size.height)
        }
        let width = min(820, screen.width - 80)
        return NSRect(x: screen.midX - width / 2, y: screen.minY + 90, width: width, height: horizontalHeight)
    }

    private func restoredFrame(vertical: Bool) -> NSRect {
        guard var frame = settings.frame(vertical: vertical),
              NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) })
        else { return defaultFrame(vertical: vertical) }
        frame.size.width = max(frame.width, minimumWidth)
        if !vertical { frame.size.height = horizontalHeight }
        return onScreen(frame)
    }

    private func onScreen(_ frame: NSRect) -> NSRect {
        // The screen showing most of the frame, which need not be the panel's current one.
        func overlap(_ screen: NSScreen) -> CGFloat {
            let shared = screen.frame.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let screen = (NSScreen.screens.max { overlap($0) < overlap($1) } ?? NSScreen.main)?.visibleFrame else { return frame }
        var frame = frame
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
        // A window never rests inside an edge's reach without sitting on it.
        return SnappingDragView.attracted(frame, to: screen, docking: true)
    }

    private func saveFrame() {
        settings.setFrame(panel.frame, vertical: mode.isVertical)
    }

    func windowDidMove(_ notification: Notification) {
        saveFrame()
        updateHalo()
    }

    func windowDidResize(_ notification: Notification) {
        saveFrame()
        updateHalo()
    }
}
