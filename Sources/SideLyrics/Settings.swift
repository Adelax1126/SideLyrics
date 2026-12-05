import AppKit

enum DisplayMode: String, CaseIterable {
    case single, double, vertical

    var title: String {
        switch self {
        case .single: return "单行"
        case .double: return "双行"
        case .vertical: return "竖屏"
        }
    }
    var symbol: String {
        switch self {
        case .single: return "minus"
        case .double: return "equal"
        case .vertical: return "list.bullet"
        }
    }
    var isVertical: Bool { self == .vertical }
}

enum TextTone: String, CaseIterable {
    case auto, light, dark

    var title: String {
        switch self {
        case .auto: return "跟随系统外观"
        case .light: return "浅色文字"
        case .dark: return "深色文字"
        }
    }
}

final class Settings {
    static let shared = Settings()
    static let highlights: [(name: String, hex: String)] = [
        ("珊瑚红", "F04B5A"), ("QQ 绿", "1ECE9A"), ("天空蓝", "3B9BFF"),
        ("琥珀黄", "FFC53D"), ("丁香紫", "A980FF"), ("纯白", "FFFFFF"),
    ]

    private let defaults = UserDefaults.standard

    var mode: DisplayMode {
        get { DisplayMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .vertical }
        set { defaults.set(newValue.rawValue, forKey: "mode") }
    }
    var tone: TextTone {
        get { TextTone(rawValue: defaults.string(forKey: "tone") ?? "") ?? .auto }
        set { defaults.set(newValue.rawValue, forKey: "tone") }
    }
    var fontSize: CGFloat {
        get { defaults.object(forKey: "fontSize") == nil ? 24 : CGFloat(defaults.double(forKey: "fontSize")) }
        set { defaults.set(Double(newValue), forKey: "fontSize") }
    }
    var highlightHex: String {
        get { defaults.string(forKey: "highlight") ?? Settings.highlights[0].hex }
        set { defaults.set(newValue, forKey: "highlight") }
    }
    var locked: Bool {
        get { defaults.bool(forKey: "locked") }
        set { defaults.set(newValue, forKey: "locked") }
    }
    var visible: Bool {
        get { defaults.object(forKey: "visible") == nil ? true : defaults.bool(forKey: "visible") }
        set { defaults.set(newValue, forKey: "visible") }
    }

    /// The horizontal (single/double line) and vertical layouts remember separate frames.
    func frame(vertical: Bool) -> NSRect? {
        guard let string = defaults.string(forKey: vertical ? "frame.vertical" : "frame.horizontal") else { return nil }
        let rect = NSRectFromString(string)
        return rect.width > 0 && rect.height > 0 ? rect : nil
    }
    func setFrame(_ frame: NSRect, vertical: Bool) {
        defaults.set(NSStringFromRect(frame), forKey: vertical ? "frame.vertical" : "frame.horizontal")
    }
}

extension NSColor {
    convenience init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0xFFFFFF
        self.init(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                  blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}
