import AppKit

/// Borderless overlay panel that never takes keyboard focus away from the app in front.
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        // After isFloatingPanel, which resets the level to .floating.
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

/// Small icon (and optional title) button that works on the first click in an inactive window.
final class OverlayButton: NSButton {
    private let handler: () -> Void

    init(symbol: String, title: String? = nil, tip: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        isBordered = false
        toolTip = tip
        target = self
        action = #selector(fire)
        wantsLayer = true
        layer?.cornerRadius = 5
        contentTintColor = .white
        setSymbol(symbol)
        if let title {
            attributedTitle = NSAttributedString(string: " " + title, attributes: [
                .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            ])
            imagePosition = .imageLeading
            // Keep the icon next to the title instead of pinned to the button's leading edge.
            imageHugsTitle = true
        } else {
            imagePosition = .imageOnly
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: 28).isActive = true
            heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setSymbol(_ name: String) {
        image = NSImage(systemSymbolName: name, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
    @objc private func fire() { handler() }
}

/// Content view that moves and resizes its borderless window: dragging the body moves it,
/// dragging an edge or corner resizes it, and the pointer shows which of the two will happen.
///
/// Screen edges attract the window like a surface attracts a drop: inside `reach` the window
/// is drawn towards the edge, inside `dockDistance` it sits on it, and letting go anywhere
/// inside `reach` lets the edge absorb it.
final class SnappingDragView: NSView {
    /// Gap (in points) below which a screen edge starts pulling the window.
    static let reach: CGFloat = 32
    /// Gap below which the window sits on the edge.
    static let dockDistance: CGFloat = 14

    /// Called when a drag or the glide after it starts and ends.
    var onInteractionChange: (() -> Void)?
    /// Visible frame of the screen the window is currently attracted to.
    private(set) var attractionBounds: NSRect?
    var isInteracting: Bool { drag != nil || snapTimer != nil }
    private static let edgeGrip: CGFloat = 8
    private static let cornerGrip: CGFloat = 18
    /// Time constant of the glide onto (and off) a screen edge.
    private static let snapEase = 0.07

    private struct Grip: OptionSet {
        let rawValue: Int
        static let left = Grip(rawValue: 1), right = Grip(rawValue: 2), bottom = Grip(rawValue: 4), top = Grip(rawValue: 8)
    }
    private enum Drag {
        case move(mouse: NSPoint, origin: NSPoint)
        case resize(grip: Grip, mouse: NSPoint, frame: NSRect)
    }

    private var drag: Drag?
    // While moving, the window sits at the pointer-driven origin plus a snap offset that eases
    // towards the pull of the nearest screen edge, so snapping glides instead of jumping.
    private var freeOrigin = NSPoint.zero
    private var snapOffset = CGSize.zero
    private var snapTarget = CGSize.zero
    private var snapTimer: Timer?
    private var lastTick = CACurrentMediaTime()

    /// A background app normally cannot change the pointer; this (private) window-server switch
    /// allows it, so the resize cursors show without the overlay ever becoming active.
    private static let allowsBackgroundCursor: Bool = {
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let images = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connection = dlsym(images, "_CGSDefaultConnection"),
              let setProperty = dlsym(images, "CGSSetConnectionProperty") else { return false }
        let id = unsafeBitCast(connection, to: Connection.self)()
        return unsafeBitCast(setProperty, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        _ = Self.allowsBackgroundCursor
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Pointer

    override func mouseEntered(with event: NSEvent) { updateCursor(event) }
    override func mouseMoved(with event: NSEvent) { updateCursor(event) }
    override func mouseExited(with event: NSEvent) { if drag == nil { NSCursor.arrow.set() } }

    private func updateCursor(_ event: NSEvent) {
        guard drag == nil else { return }
        cursor(for: grip(at: convert(event.locationInWindow, from: nil))).set()
    }

    /// The edges a press at `point` would resize; empty means it moves the window.
    private func grip(at point: NSPoint) -> Grip {
        guard let window, !(hitTest(convert(point, to: superview)) is NSControl) else { return [] }
        let left = point.x, right = bounds.width - point.x, bottom = point.y, top = bounds.height - point.y
        let nearX = min(left, right), nearY = min(bottom, top)
        let corner = nearX <= Self.cornerGrip && nearY <= Self.cornerGrip
        var grip: Grip = []
        // The single / double line layouts have a fixed height, so only their sides resize.
        if window.minSize.width < window.maxSize.width, nearX <= Self.edgeGrip || corner {
            grip.insert(left <= right ? .left : .right)
        }
        if window.minSize.height < window.maxSize.height, nearY <= Self.edgeGrip || corner {
            grip.insert(bottom <= top ? .bottom : .top)
        }
        return grip
    }

    private func cursor(for grip: Grip) -> NSCursor {
        if grip.isEmpty { return .arrow }
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch grip {
            case [.left]: position = .left
            case [.right]: position = .right
            case [.top]: position = .top
            case [.bottom]: position = .bottom
            case [.top, .left]: position = .topLeft
            case [.top, .right]: position = .topRight
            case [.bottom, .left]: position = .bottomLeft
            default: position = .bottomRight
            }
            return .frameResize(position: position, directions: .all)
        }
        if grip.isDisjoint(with: [.top, .bottom]) { return .resizeLeftRight }
        if grip.isDisjoint(with: [.left, .right]) { return .resizeUpDown }
        return .crosshair
    }

    // MARK: - Dragging

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let grip = grip(at: convert(event.locationInWindow, from: nil))
        if grip.isEmpty {
            freeOrigin = window.frame.origin
            snapOffset = .zero
            snapTarget = .zero
            drag = .move(mouse: NSEvent.mouseLocation, origin: window.frame.origin)
        } else {
            drag = .resize(grip: grip, mouse: NSEvent.mouseLocation, frame: window.frame)
        }
        attractionBounds = window.screen?.visibleFrame
        onInteractionChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let drag else { return }
        let mouse = NSEvent.mouseLocation
        switch drag {
        case let .move(start, origin):
            freeOrigin = NSPoint(x: origin.x + mouse.x - start.x, y: origin.y + mouse.y - start.y)
            let frame = NSRect(origin: freeOrigin, size: window.frame.size)
            // The screen under the pointer attracts, so a window can still cross displays.
            attractionBounds = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? window.screen)?.visibleFrame
            let pulled = attractionBounds.map { Self.attracted(frame, to: $0, docking: false) } ?? frame
            snapTarget = CGSize(width: pulled.minX - freeOrigin.x, height: pulled.minY - freeOrigin.y)
            applyOrigin()
            startSnapTimer()
        case let .resize(grip, start, frame):
            let dx = mouse.x - start.x, dy = mouse.y - start.y
            let minimum = window.minSize, maximum = window.maxSize
            var new = frame
            if grip.contains(.right) { new.size.width = min(max(frame.width + dx, minimum.width), maximum.width) }
            if grip.contains(.left) {
                new.size.width = min(max(frame.width - dx, minimum.width), maximum.width)
                new.origin.x = frame.maxX - new.width
            }
            if grip.contains(.top) { new.size.height = min(max(frame.height + dy, minimum.height), maximum.height) }
            if grip.contains(.bottom) {
                new.size.height = min(max(frame.height - dy, minimum.height), maximum.height)
                new.origin.y = frame.maxY - new.height
            }
            window.setFrame(new, display: true)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let window, let drag {
            // Let go within reach of an edge and the edge absorbs the window.
            if case .resize = drag {
                freeOrigin = window.frame.origin
                snapOffset = .zero
            }
            let frame = NSRect(origin: freeOrigin, size: window.frame.size)
            let docked = attractionBounds.map { Self.attracted(frame, to: $0, docking: true) } ?? frame
            snapTarget = CGSize(width: docked.minX - freeOrigin.x, height: docked.minY - freeOrigin.y)
            startSnapTimer()
        }
        drag = nil
        updateCursor(event)
    }

    private func applyOrigin() {
        window?.setFrameOrigin(NSPoint(x: freeOrigin.x + snapOffset.width, y: freeOrigin.y + snapOffset.height))
    }

    private func startSnapTimer() {
        guard snapTimer == nil else { return }
        lastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.easeSnap() }
        RunLoop.main.add(timer, forMode: .common)
        snapTimer = timer
    }

    private func easeSnap() {
        let now = CACurrentMediaTime()
        let blend = CGFloat(1 - exp(-(now - lastTick) / Self.snapEase))
        lastTick = now
        snapOffset.width += (snapTarget.width - snapOffset.width) * blend
        snapOffset.height += (snapTarget.height - snapOffset.height) * blend
        if abs(snapTarget.width - snapOffset.width) < 0.3, abs(snapTarget.height - snapOffset.height) < 0.3 {
            snapOffset = snapTarget
            if !isMoving {
                snapTimer?.invalidate()
                snapTimer = nil
            }
        }
        applyOrigin()
        if snapTimer == nil { onInteractionChange?() }
    }

    private var isMoving: Bool {
        if case .move = drag { return true }
        return false
    }

    /// Where a frame ends up under the pull of the edges of `bounds`. While dragging the
    /// window lags the pointer inside `reach` (stretching the neck that joins it to the edge);
    /// `docking` puts anything inside `reach` straight onto the edge.
    static func attracted(_ frame: NSRect, to bounds: NSRect, docking: Bool) -> NSRect {
        func gap(_ free: CGFloat) -> CGFloat {
            if free >= reach { return free }
            if docking || free <= dockDistance { return 0 }
            return free * pow((free - dockDistance) / (reach - dockDistance), 0.6)
        }
        var frame = frame
        let left = frame.minX - bounds.minX, right = bounds.maxX - frame.maxX
        if left <= right {
            frame.origin.x = bounds.minX + gap(left)
        } else {
            frame.origin.x = bounds.maxX - frame.width - gap(right)
        }
        let bottom = frame.minY - bounds.minY, top = bounds.maxY - frame.maxY
        if bottom <= top {
            frame.origin.y = bounds.minY + gap(bottom)
        } else {
            frame.origin.y = bounds.maxY - frame.height - gap(top)
        }
        return frame
    }
}

final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func fire() { handler() }
}

/// Menu row with a value and − / + buttons; clicking them does not dismiss the menu.
final class StepperMenuRow: NSView {
    private let valueLabel = NSTextField(labelWithString: "")
    private let value: () -> String
    private let step: (Bool) -> Void

    static func item(title: String, value: @escaping () -> String, step: @escaping (_ up: Bool) -> Void) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = StepperMenuRow(title: title, value: value, step: step)
        return item
    }

    private init(title: String, value: @escaping () -> String, step: @escaping (Bool) -> Void) {
        self.value = value
        self.step = step
        super.init(frame: NSRect(x: 0, y: 0, width: 230, height: 26))
        autoresizingMask = .width

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .menuFont(ofSize: 0)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        valueLabel.alignment = .center
        valueLabel.textColor = .secondaryLabelColor
        let minus = button("minus", #selector(decrease)), plus = button("plus", #selector(increase))
        let stack = NSStackView(views: [titleLabel, NSView(), minus, valueLabel, plus])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 12)
        stack.frame = bounds
        stack.autoresizingMask = [.width, .height]
        valueLabel.widthAnchor.constraint(equalToConstant: 76).isActive = true
        addSubview(stack)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func button(_ symbol: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!, target: self, action: action)
        button.bezelStyle = .circular
        button.controlSize = .small
        return button
    }

    private func refresh() { valueLabel.stringValue = value() }
    @objc private func decrease() { step(false); refresh() }
    @objc private func increase() { step(true); refresh() }
}

extension NSMenu {
    func addHeader(_ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
    }
}
