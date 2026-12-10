import AppKit
import Core
import SwiftUI

/// App-wide text zoom (⌘+ / ⌘− / ⌘0). `dynamicTypeSize` has no effect on macOS,
/// so sizes are computed here from the macOS text style sizes times the scale.
enum UIScale {
    static let steps: [Double] = [0.85, 0.92, 1.0, 1.1, 1.2, 1.35, 1.5, 1.7]
    static let key = "uiScale"

    static var current: Double {
        let v = UserDefaults.standard.double(forKey: key)
        return v == 0 ? 1 : v
    }

    static func set(_ v: Double) {
        UserDefaults.standard.set(v, forKey: key)
        Log.shared.info(.ui, "text size", ["scale": .double(v)])
    }

    static func bigger() { step(+1) }
    static func smaller() { step(-1) }
    static func reset() { set(1) }

    private static func step(_ d: Int) {
        let i = steps.firstIndex { $0 >= current - 0.001 } ?? steps.firstIndex(of: 1)!
        set(steps[max(0, min(steps.count - 1, i + d))])
    }

    /// macOS point sizes of the text styles.
    static func base(_ s: Font.TextStyle) -> CGFloat {
        switch s {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline: 13
        case .subheadline: 11
        case .body: 13
        case .callout: 12
        case .footnote: 10
        case .caption: 10
        case .caption2: 10
        @unknown default: 13
        }
    }
}

private struct UIScaleKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    var uiScale: Double {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

struct ScaledFont: ViewModifier {
    @Environment(\.uiScale) private var scale
    var style: Font.TextStyle?
    var size: CGFloat?
    var weight: Font.Weight?
    var design: Font.Design?
    var monospacedDigit = false

    func body(content: Content) -> some View {
        let base = size ?? UIScale.base(style ?? .body)
        let w = weight ?? (style == .headline ? .semibold : .regular)
        var f = Font.system(size: base * scale, weight: w, design: design ?? .default)
        if monospacedDigit { f = f.monospacedDigit() }
        return content.font(f)
    }
}

extension View {
    func sFont(_ style: Font.TextStyle, weight: Font.Weight? = nil, design: Font.Design? = nil, monospacedDigit: Bool = false) -> some View {
        modifier(ScaledFont(style: style, weight: weight, design: design, monospacedDigit: monospacedDigit))
    }

    func sFont(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }

    /// Root of every window: puts the scale into the environment and scales unstyled text.
    func uiScaled() -> some View { modifier(UIScaleRoot()) }
}

struct UIScaleRoot: ViewModifier {
    @AppStorage(UIScale.key) private var scale = 1.0

    func body(content: Content) -> some View {
        content
            .environment(\.uiScale, scale)
            .font(.system(size: 13 * scale))
    }
}

/// ⌘= (the unshifted ⌘+ key) also zooms in, without a second menu item.
@MainActor
enum ZoomKeyMonitor {
    private static var monitor: Any?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods == .command, e.keyCode == 24 { // kVK_ANSI_Equal
                UIScale.bigger()
                return nil
            }
            return e
        }
    }
}

struct TextSizeCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Крупнее") { UIScale.bigger() }.keyboardShortcut("+", modifiers: .command)
            Button("Мельче") { UIScale.smaller() }.keyboardShortcut("-", modifiers: .command)
            Button("Обычный размер") { UIScale.reset() }.keyboardShortcut("0", modifiers: .command)
        }
    }
}
