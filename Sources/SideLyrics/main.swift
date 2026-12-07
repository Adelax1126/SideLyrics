import AppKit

let arguments = CommandLine.arguments
if arguments.count >= 4, arguments[1] == "--fetch" {
    // Developer check: SideLyrics --fetch <title> <artist> [duration] [qqMusic | netease]
    let track = Track(title: arguments[2], artist: arguments[3], duration: arguments.count > 4 ? Double(arguments[4]) ?? 0 : 0,
                      player: arguments.count > 5 ? Player(rawValue: arguments[5]) ?? .qqMusic : .qqMusic)
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        if let lyrics = await LyricFetcher().fetch(track) {
            for line in lyrics.lines {
                print(String(format: "[%7.2f +%5.2f] %@  (%d words)", line.start, line.duration, line.text, line.words.count))
            }
        } else {
            print("no lyrics")
        }
        done.signal()
    }
    done.wait()
    exit(0)
}

if arguments.count >= 5, arguments[1] == "--local" {
    // Developer check: SideLyrics --local <qqmusic.sqlite | default> <title> <artist> [duration]
    let library = arguments[2] == "default" ? QQLocalLibrary() : QQLocalLibrary(path: arguments[2])
    let track = Track(title: arguments[3], artist: arguments[4], duration: arguments.count > 5 ? Double(arguments[5]) ?? 0 : 0)
    print(library.songMID(for: track) ?? "(miss)", "| access:", library.access)
    exit(0)
}

if arguments.count >= 3, arguments[1] == "--snapshot" {
    // Developer check: SideLyrics --snapshot <dir> [file.lrc] renders every layout offscreen to
    // PNG files, with the given lyrics or, without a file, a song fetched online.
    _ = NSApplication.shared
    let directory = URL(fileURLWithPath: arguments[2])
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var lyrics: Lyrics?
    if arguments.count > 3 {
        lyrics = (try? String(contentsOfFile: arguments[3], encoding: .utf8)).flatMap(Lyrics.parse(lrc:))
    } else {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            lyrics = await LyricFetcher().fetch(Track(title: "星座书上", artist: "许嵩", duration: 238))
            done.signal()
        }
        done.wait()
    }
    let shots: [(String, DisplayMode, NSSize, Bool, Double)] = [
        ("vertical-dark-text", .vertical, NSSize(width: 400, height: 520), false, 73.2),
        ("vertical-light-text", .vertical, NSSize(width: 300, height: 520), true, 73.2),
        ("double", .double, NSSize(width: 760, height: 100), true, 73.2),
        ("double-odd", .double, NSSize(width: 760, height: 100), false, 80.5),
        ("single", .single, NSSize(width: 760, height: 60), true, 73.2),
        ("single-overflow", .single, NSSize(width: 260, height: 60), false, 75.5),
        ("placeholder", .vertical, NSSize(width: 300, height: 200), true, 0),
        // Each text tone on the backdrop it was not chosen for: it has to stay readable there.
        ("light-text-on-light", .vertical, NSSize(width: 360, height: 420), true, 73.2),
        ("dark-text-on-dark", .vertical, NSSize(width: 360, height: 420), false, 73.2),
    ]
    for (name, mode, size, light, time) in shots {
        let view = LyricView(frame: NSRect(origin: .zero, size: size))
        view.mode = mode
        view.lyrics = name == "placeholder" ? nil : lyrics
        view.placeholder = "星座书上 - 许嵩"
        view.textColor = light ? NSColor(white: 0.97, alpha: 1) : NSColor(white: 0.11, alpha: 1)
        view.outlineColor = light ? NSColor.black.withAlphaComponent(0.7) : NSColor.white.withAlphaComponent(0.85)
        view.shadowColor = light ? NSColor.black.withAlphaComponent(0.35) : .clear
        view.position = { time }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        let darkBackdrop = name.hasSuffix("-on-dark") || (light && !name.hasSuffix("-on-light"))
        (darkBackdrop ? NSColor(hex: "24262B") : NSColor(hex: "F9DFE2")).setFill()
        NSRect(origin: .zero, size: size).fill()
        view.displayIgnoringOpacity(view.bounds, in: context)
        NSGraphicsContext.current = nil
        let png = rep.representation(using: .png, properties: [:])!
        try! png.write(to: directory.appendingPathComponent(name + ".png"))
    }
    // The whole window with its hover chrome forced on, in each layout.
    let controller = LyricWindowController()
    controller.lyricView.lyrics = lyrics
    controller.lyricView.position = { 73.2 }
    controller.setLocked(true)
    controller.setVisible(true)
    for mode in DisplayMode.allCases {
        controller.setMode(mode)
        let root = controller.panel.contentView!
        root.subviews.forEach { $0.alphaValue = 1 }
        RunLoop.main.run(until: Date() + 0.4)
        let size = root.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        NSColor(hex: "5B7C99").setFill()
        NSRect(origin: .zero, size: size).fill()
        if let layer = root.layer { layer.render(in: context.cgContext) } else { root.displayIgnoringOpacity(root.bounds, in: context) }
        NSGraphicsContext.current = nil
        try! rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("window-\(mode.rawValue).png"))
        print(mode.rawValue, controller.panel.frame, "layered:", root.layer != nil)
    }
    // The unlock pill shown while hovering a locked window.
    if let pill = controller.unlockPanel.contentView {
        controller.unlockPanel.orderFrontRegardless()
        RunLoop.main.run(until: Date() + 0.3)
        let size = pill.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 4, pixelsHigh: Int(size.height) * 4,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        pill.layer?.render(in: context.cgContext)
        NSGraphicsContext.current = nil
        try! rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("unlock-pill.png"))
    }
    // A settings-menu stepper row.
    if let row = StepperMenuRow.item(title: "歌词偏移", value: { "提前 0.5 秒" }, step: { _ in }).view {
        row.layoutSubtreeIfNeeded()
        let rep = row.bitmapImageRepForCachingDisplay(in: row.bounds)!
        row.cacheDisplay(in: row.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("stepper-row.png"))
    }
    // Edge attraction: free gap -> gap while dragging / after letting go.
    let screen = NSRect(x: 0, y: 0, width: 1800, height: 1100)
    for free in [60, 32, 30, 26, 22, 18, 14, 8, -20] as [CGFloat] {
        let frame = NSRect(x: 1800 - 400 - free, y: 300, width: 400, height: 500)
        let dragging = SnappingDragView.attracted(frame, to: screen, docking: false)
        let released = SnappingDragView.attracted(frame, to: screen, docking: true)
        print(String(format: "free gap %5.1f -> dragging %5.1f, released %5.1f", free, 1800 - dragging.maxX, 1800 - released.maxX))
    }
    // The droplet background at a series of gaps to the right screen edge, then docked in a corner.
    let reach = SnappingDragView.reach
    let body = NSRect(x: reach, y: reach, width: 110, height: 170)
    let gapSeries: [CGFloat] = [30, 24, 18, 13, 10, 8, 6, 4, 2, 0]
    var allCases: [(String, DropletShape.Gaps, Bool)] = gapSeries.map { ("\(Int($0))", DropletShape.Gaps(right: $0), true) }
    allCases.insert(("free", DropletShape.Gaps(), true), at: 0)
    allCases.append(("rest 0", DropletShape.Gaps(right: 0), false))
    allCases.append(("right+top 18", DropletShape.Gaps(right: 0, top: 18), true))
    allCases.append(("corner", DropletShape.Gaps(right: 0, top: 0), false))
    for (part, cases) in [Array(allCases[0..<7]), Array(allCases[7...])].enumerated() {
    let cell = NSSize(width: body.width + reach * 2, height: body.height + reach * 2)
    let strip = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell.width) * cases.count * 2, pixelsHigh: Int(cell.height) * 2,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    strip.size = NSSize(width: cell.width * CGFloat(cases.count), height: cell.height)
    let stripContext = NSGraphicsContext(bitmapImageRep: strip)!
    NSGraphicsContext.current = stripContext
    NSColor(hex: "5B7C99").setFill()
    NSRect(origin: .zero, size: strip.size).fill()
    for (index, (label, gaps, necks)) in cases.enumerated() {
        let cg = stripContext.cgContext
        cg.saveGState()
        cg.translateBy(x: cell.width * CGFloat(index), y: 0)
        // The screen edges this cell's body is attracted to.
        NSColor.black.withAlphaComponent(0.5).setFill()
        if let gap = gaps.right { NSRect(x: body.maxX + gap, y: 0, width: 1, height: cell.height).fill() }
        if let gap = gaps.top { NSRect(x: 0, y: body.maxY + gap, width: cell.width, height: 1).fill() }
        cg.addPath(DropletShape.path(body: body, gaps: gaps, stretching: necks, radius: 12, reach: reach))
        cg.setFillColor(NSColor.white.withAlphaComponent(0.88).cgColor)
        cg.setStrokeColor(NSColor.black.withAlphaComponent(0.25).cgColor)
        cg.drawPath(using: .fillStroke)
        (label as NSString).draw(at: NSPoint(x: body.minX + 8, y: body.midY), withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
        cg.restoreGState()
    }
    NSGraphicsContext.current = nil
    try! strip.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("droplet-\(part + 1).png"))
    }
    exit(0)
}

if arguments.count >= 2, arguments[1] == "--status" {
    // Developer check: follows the current player for a few seconds and prints the line being sung.
    let monitor = NowPlayingMonitor()
    var lyrics: Lyrics?
    var track: Track?
    monitor.onChange = {
        guard monitor.track != track else { return }
        track = monitor.track
        lyrics = nil
        guard let current = track else { return }
        Task { @MainActor in
            let fetched = await LyricFetcher().fetch(current)
            if track == current { lyrics = fetched }
        }
    }
    monitor.start()
    for _ in 0..<8 {
        RunLoop.main.run(until: Date() + 1)
        let position = monitor.position
        let line = lyrics.map { $0.lines[$0.currentIndex(at: position)].text } ?? "(no lyrics yet)"
        print(String(format: "%@ | playing=%d | %.2fs / %.0fs | %@", track.map { "[\($0.player)] \($0.title) - \($0.artist)" } ?? "(nothing)",
                     monitor.isPlaying ? 1 : 0, position, track?.duration ?? 0, line))
    }
    monitor.stop()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
