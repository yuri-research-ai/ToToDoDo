import AppKit
import Core
import SwiftUI

/// Spotlight-style panel over any app. Non-activating: the app underneath keeps
/// being the active app; the panel only takes keyboard focus while it is shown.
final class QuickEntryNSPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func resignKey() {
        super.resignKey()
        orderOut(nil)
    }
}

@MainActor
final class QuickEntryController {
    static let shared = QuickEntryController()
    private var panel: QuickEntryNSPanel?
    var model: AppModel?

    func toggle() {
        if let p = panel, p.isVisible { p.orderOut(nil); return }
        show()
    }

    func show() {
        guard let model else { return }
        let p = panel ?? makePanel(model)
        panel = p
        // Center horizontally, upper third of the screen with the mouse.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.minY + f.height * 0.68))
        }
        NotificationCenter.default.post(name: .quickEntryShown, object: nil)
        p.makeKeyAndOrderFront(nil)
        Log.shared.info(.hotkey, "quick entry shown")
    }

    func hide() { panel?.orderOut(nil) }

    private func makePanel(_ model: AppModel) -> QuickEntryNSPanel {
        let p = QuickEntryNSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 118),
                                  styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.backgroundColor = .clear
        let host = NSHostingView(rootView: QuickEntryView(close: { [weak self] in self?.hide() }).environmentObject(model).uiScaled())
        p.contentView = host
        return p
    }
}

extension Notification.Name {
    static let quickEntryShown = Notification.Name("totododo.quickEntryShown")
}

struct QuickEntryView: View {
    @EnvironmentObject var model: AppModel
    let close: () -> Void
    @LocalState private var text = ""
    @LocalState private var flash: String?
    @FocusState private var focused: Bool

    var preview: QuickEntry { QuickEntry.parse(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill").sFont(.title2).foregroundStyle(Color.accentColor)
                TextField("Новая задача — !1 #тег @завтра, ссылка", text: $text)
                    .textFieldStyle(.plain)
                    .sFont(size: 22)
                    .focused($focused)
                    .onSubmit(submit)
            }
            HStack(spacing: 10) {
                if let f = flash {
                    Label(f, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if !text.isEmpty {
                    let e = preview
                    if let p = e.priority { Text("P\(p)").foregroundStyle(PriorityStyle.color(p)) }
                    if e.today { Label("Сегодня", systemImage: "star.fill").foregroundStyle(.yellow) }
                    if let d = e.dueAt { Label(DueFormat.short(d), systemImage: "calendar") }
                    ForEach(e.tags, id: \.self) { Text("#\($0)") }
                    ForEach(e.links, id: \.externalID) { l in Label(l.externalID, systemImage: "link") }
                } else {
                    Text("↩ добавить во «Входящие» · ⌘↩ добавить и открыть · esc закрыть")
                }
                Spacer()
            }
            .sFont(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(18)
        .frame(width: 620)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: .quickEntryShown)) { _ in
            flash = nil
            focused = true
        }
        .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            if let t = create() {
                model.sidebar = .inbox
                model.selection = [t.id]
                OpenWindow.open("main")
                NSApp.activate(ignoringOtherApps: true)
                close()
            }
            return .handled
        }
    }

    @discardableResult
    func create() -> TaskItem? {
        let e = QuickEntry.parse(text)
        guard !e.title.isEmpty else { return nil }
        var draft = TaskItem(title: e.title, status: .inbox, priority: e.priority ?? 2, today: e.today, dueAt: e.dueAt, tags: e.tags)
        draft.title = e.title
        do {
            let trace = Trace.new()
            Log.shared.info(.ui, "quick_entry", ["links": .int(e.links.count)], trace: trace)
            let t = try model.store.create(draft, links: e.links, trace: trace)
            text = ""
            return t
        } catch {
            flash = "\(error)"
            return nil
        }
    }

    func submit() {
        if let t = create() {
            flash = "Добавлено: \(t.title)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { close() }
        }
    }
}
