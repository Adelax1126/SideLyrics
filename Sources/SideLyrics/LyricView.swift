import AppKit

/// Draws the lyrics with a karaoke fill on the current line, in one of three layouts:
/// a single line, two staggered lines, or a scrolling multi-line column ("竖屏").
final class LyricView: NSView {
    var lyrics: Lyrics? { didSet { resetLayout() } }
    var placeholder = "" { didSet { resetLayout() } }
    var mode: DisplayMode = .vertical { didSet { resetLayout() } }
    var fontSize: CGFloat = 24 { didSet { resetLayout() } }
    var highlightColor = NSColor(hex: "F04B5A") { didSet { needsDisplay = true } }
    var textColor = NSColor.white { didSet { needsDisplay = true } }
    var shadowColor = NSColor.black.withAlphaComponent(0.5) { didSet { needsDisplay = true } }
    /// When set, glyphs get a crisp outline in this colour, which keeps them readable on
    /// backdrops of any brightness (a soft shadow alone only works against its opposite).
    var outlineColor: NSColor? { didSet { needsDisplay = true } }
    var position: () -> Double = { 0 }
    var isPlaying: () -> Bool = { false }

    private struct Row { let line: CTLine; let range: NSRange; let width: CGFloat }
    private struct LayoutKey: Hashable { let index: Int; let bold: Bool; let wrap: CGFloat }
    private enum Alignment { case left, center, right }

    private var layouts = [LayoutKey: [Row]]()
    private var columnMetrics: (wrap: CGFloat, tops: [CGFloat], heights: [CGFloat])?
    private var scrollY: CGFloat?
    private var scrolling = false
    /// Line last drawn as current, and the area its karaoke fill animates in. Between line
    /// changes only that area is redrawn, which keeps the 60 fps fill cheap.
    private var drawnIndex = -1
    private var activeRect = NSRect.zero
    private var tickCount = 0
    private var lastFrameTime = CACurrentMediaTime()
    private var timer: Timer?

    private let horizontalPadding: CGFloat = 16
    private var rowHeight: CGFloat { ceil(fontSize * 1.32) }
    private var wrappedRowGap: CGFloat { round(fontSize * 0.12) }
    private var lineGap: CGFloat { round(fontSize * 0.95) }
    private var doubleRowGap: CGFloat { round(fontSize * 0.3) }

    /// Height the view needs in the single / double line layouts.
    func horizontalContentHeight(for mode: DisplayMode) -> CGFloat {
        (mode == .double ? rowHeight * 2 + doubleRowGap : rowHeight) + 12
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func viewDidMoveToWindow() {
        timer?.invalidate()
        guard window != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    private func tick() {
        guard window?.isVisible == true, isPlaying() || scrolling, let lyrics, !lyrics.lines.isEmpty else { return }
        tickCount &+= 1
        if scrolling || activeRect.isEmpty || lyrics.currentIndex(at: position()) != drawnIndex {
            needsDisplay = true
        } else if tickCount % 2 == 0 {
            // The fill itself is fine at 30 fps; only scrolling uses every tick.
            setNeedsDisplay(activeRect)
        }
    }

    private func resetLayout() {
        layouts.removeAll()
        columnMetrics = nil
        scrollY = nil
        activeRect = .zero
        needsDisplay = true
    }

    // MARK: - Text layout

    private func font(bold: Bool) -> NSFont {
        .systemFont(ofSize: fontSize, weight: bold ? .semibold : .regular)
    }

    private func attributed(_ text: String, bold: Bool) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: font(bold: bold),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
    }

    /// Rows of a line, wrapped to `wrap` when given. `index` is -1 for the placeholder.
    private func rows(_ text: String, index: Int, bold: Bool, wrap: CGFloat?) -> [Row] {
        let key = LayoutKey(index: index, bold: bold, wrap: wrap ?? 0)
        if let cached = layouts[key] { return cached }
        let ns = text as NSString
        var ranges = [NSRange]()
        if let wrap {
            // Breaks are always computed with the bold face so that a line keeps its rows
            // (and the column its geometry) when it becomes the current line.
            let typesetter = CTTypesetterCreateWithAttributedString(attributed(text, bold: true))
            var start = 0
            while start < ns.length {
                let count = max(CTTypesetterSuggestLineBreak(typesetter, start, Double(wrap)), 1)
                ranges.append(NSRange(location: start, length: count))
                start += count
            }
        } else {
            ranges = [NSRange(location: 0, length: ns.length)]
        }
        let result = ranges.map { range -> Row in
            let line = CTLineCreateWithAttributedString(attributed(ns.substring(with: range), bold: bold))
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
            return Row(line: line, range: range, width: width)
        }
        layouts[key] = result
        return result
    }

    /// X offset inside `row` up to which the karaoke fill reaches for a line-level fill index.
    private func fillX(_ row: Row, _ fill: Double) -> CGFloat {
        let local = fill - Double(row.range.location)
        if local <= 0 { return 0 }
        if local >= Double(row.range.length) { return row.width }
        let index = Int(local)
        let x0 = CTLineGetOffsetForStringIndex(row.line, index, nil)
        let x1 = index + 1 >= row.range.length ? row.width : CTLineGetOffsetForStringIndex(row.line, index + 1, nil)
        return min(x0 + (x1 - x0) * CGFloat(local - Double(index)), row.width)
    }

    private func baseline(inSlotAt minY: CGFloat) -> CGFloat {
        let font = font(bold: true)
        return minY + (rowHeight - (font.ascender - font.descender)) / 2 - font.descender
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let now = CACurrentMediaTime()
        let dt = min(now - lastFrameTime, 0.1)
        lastFrameTime = now
        ctx.textMatrix = .identity
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: shadowColor.cgColor)

        let content = bounds.insetBy(dx: horizontalPadding, dy: 0)
        guard content.width > 20 else { return }
        guard let lyrics, !lyrics.lines.isEmpty else {
            drawPlaceholder(ctx, in: content)
            return
        }
        let time = position()
        let current = lyrics.currentIndex(at: time)
        let fill = lyrics.lines[current].fillIndex(at: time)
        drawnIndex = current
        switch mode {
        case .single:
            let slot = CGRect(x: content.minX, y: bounds.midY - rowHeight / 2, width: content.width, height: rowHeight)
            activeRect = slot.insetBy(dx: -horizontalPadding, dy: -12)
            drawSingleRow(ctx, lyrics.lines[current].text, index: current, in: slot, align: .center, fill: fill, color: textColor)
        case .double:
            let slots = doubleSlots(in: content)
            let next = current + 1
            activeRect = slots[current % 2].insetBy(dx: -horizontalPadding, dy: -12)
            drawSingleRow(ctx, lyrics.lines[current].text, index: current, in: slots[current % 2],
                          align: current % 2 == 0 ? .left : .right, fill: fill, color: textColor)
            if next < lyrics.lines.count {
                drawSingleRow(ctx, lyrics.lines[next].text, index: next, in: slots[next % 2],
                              align: next % 2 == 0 ? .left : .right, fill: nil, color: textColor.withAlphaComponent(0.72))
            }
        case .vertical:
            drawColumn(ctx, lyrics, current: current, fill: fill, in: content, dt: dt, dirty: dirtyRect)
        }
    }

    private func doubleSlots(in content: CGRect) -> [CGRect] {
        let gap = doubleRowGap
        return [CGRect(x: content.minX, y: bounds.midY + gap / 2, width: content.width, height: rowHeight),
                CGRect(x: content.minX, y: bounds.midY - gap / 2 - rowHeight, width: content.width, height: rowHeight)]
    }

    private func drawPlaceholder(_ ctx: CGContext, in content: CGRect) {
        guard !placeholder.isEmpty else { return }
        let color = textColor.withAlphaComponent(0.85)
        switch mode {
        case .single:
            let slot = CGRect(x: content.minX, y: bounds.midY - rowHeight / 2, width: content.width, height: rowHeight)
            drawSingleRow(ctx, placeholder, index: -1, in: slot, align: .center, fill: nil, color: color)
        case .double:
            drawSingleRow(ctx, placeholder, index: -1, in: doubleSlots(in: content)[0], align: .left, fill: nil, color: color)
        case .vertical:
            let wrapped = rows(placeholder, index: -1, bold: true, wrap: content.width)
            var top = bounds.height * 0.38 - rowHeight / 2
            for row in wrapped {
                drawRow(ctx, row, x: content.minX, baseline: baseline(inSlotAt: bounds.maxY - top - rowHeight), fill: 0, base: color, highlight: nil)
                top += rowHeight + wrappedRowGap
            }
        }
    }

    /// One unwrapped row; when it is wider than the slot it scrolls to keep the fill in view.
    private func drawSingleRow(_ ctx: CGContext, _ text: String, index: Int, in slot: CGRect, align: Alignment, fill: Double?, color: NSColor) {
        guard let row = rows(text, index: index, bold: true, wrap: nil).first else { return }
        let filled = fill.map { fillX(row, $0) } ?? 0
        var x: CGFloat
        if row.width <= slot.width {
            switch align {
            case .left: x = slot.minX
            case .center: x = slot.midX - row.width / 2
            case .right: x = slot.maxX - row.width
            }
        } else {
            x = slot.minX - min(max(filled - slot.width * 0.45, 0), row.width - slot.width)
        }
        ctx.saveGState()
        ctx.clip(to: slot.insetBy(dx: -8, dy: -12))
        drawRow(ctx, row, x: x, baseline: baseline(inSlotAt: slot.minY), fill: filled, base: color, highlight: fill == nil ? nil : highlightColor)
        ctx.restoreGState()
    }

    private func drawColumn(_ ctx: CGContext, _ lyrics: Lyrics, current: Int, fill: Double, in content: CGRect, dt: Double, dirty: NSRect) {
        let wrap = content.width
        if columnMetrics?.wrap != wrap {
            var tops = [CGFloat](), heights = [CGFloat](), y: CGFloat = 0
            for (i, line) in lyrics.lines.enumerated() {
                let count = CGFloat(rows(line.text, index: i, bold: true, wrap: wrap).count)
                let height = count * rowHeight + (count - 1) * wrappedRowGap
                tops.append(y)
                heights.append(height)
                y += height + lineGap
            }
            columnMetrics = (wrap, tops, heights)
            scrollY = nil
        }
        guard let metrics = columnMetrics else { return }

        // Ease the column so the current line sits a bit above the middle, like the reference.
        let target = metrics.tops[current] + metrics.heights[current] / 2
        var scroll = scrollY ?? target
        scroll += (target - scroll) * CGFloat(1 - exp(-dt * 7))
        scrolling = abs(target - scroll) > 0.3
        if !scrolling { scroll = target }
        scrollY = scroll

        let anchor = bounds.height * 0.38
        let fadeZone = min(bounds.height * 0.2, rowHeight * 3)
        for (i, line) in lyrics.lines.enumerated() {
            let top = metrics.tops[i] - scroll + anchor
            guard top + metrics.heights[i] > -rowHeight, top < bounds.height + rowHeight else { continue }
            let isCurrent = i == current
            let lineRect = CGRect(x: 0, y: bounds.maxY - top - metrics.heights[i], width: bounds.width, height: metrics.heights[i]).insetBy(dx: 0, dy: -12)
            if isCurrent { activeRect = lineRect }
            guard lineRect.intersects(dirty) else { continue }
            let distance = abs(i - current)
            let dim: CGFloat = isCurrent ? 1 : distance == 1 ? 0.8 : distance == 2 ? 0.68 : 0.56
            for (r, row) in rows(line.text, index: i, bold: isCurrent, wrap: wrap).enumerated() {
                let rowTop = top + CGFloat(r) * (rowHeight + wrappedRowGap)
                let center = rowTop + rowHeight / 2
                let edge = isCurrent ? 1 : min(max(min(center, bounds.height - center) / fadeZone, 0), 1)
                guard edge > 0.02 else { continue }
                drawRow(ctx, row, x: content.minX, baseline: baseline(inSlotAt: bounds.maxY - rowTop - rowHeight),
                        fill: isCurrent ? fillX(row, fill) : 0, base: textColor.withAlphaComponent(dim * edge),
                        highlight: isCurrent ? highlightColor : nil)
            }
        }
    }

    /// Draws `row` with its first `fill` points in the highlight colour and the rest in `base`.
    private func drawRow(_ ctx: CGContext, _ row: Row, x: CGFloat, baseline: CGFloat, fill: CGFloat, base: NSColor, highlight: NSColor?) {
        let pad: CGFloat = 12
        let clipY = baseline - fontSize * 0.5 - pad, clipHeight = fontSize * 1.7 + pad * 2
        func pass(_ color: NSColor, from: CGFloat, to: CGFloat) {
            guard to > from else { return }
            ctx.saveGState()
            ctx.clip(to: CGRect(x: from, y: clipY, width: to - from, height: clipHeight))
            ctx.setFillColor(color.cgColor)
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(row.line, ctx)
            ctx.restoreGState()
        }
        if let outlineColor {
            // Stroked first and without shadow; the fills below cover its inner half.
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setTextDrawingMode(.stroke)
            ctx.setLineWidth(max(2, fontSize * 0.13))
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(outlineColor.withAlphaComponent(outlineColor.alphaComponent * base.alphaComponent).cgColor)
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(row.line, ctx)
            ctx.restoreGState()
        }
        let none = highlight == nil || fill <= 0.01
        let full = !none && fill >= row.width - 0.01
        let split = x + min(max(fill, 0), row.width)
        if !full { pass(base, from: none ? x - pad : split, to: x + row.width + pad) }
        if !none, let highlight { pass(highlight, from: x - pad, to: full ? x + row.width + pad : split) }
    }
}
