import AppKit
import Core
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if args.count > 1, args[1] == "mcp-stdio" {
            StdioBridgeCommand.run()
            return
        }
        if args.count > 2, args[1] == "export-prompts" {
            ExportPromptsCommand.run(args[2])
            return
        }
        ToToDoDoApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServiceProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            let env = AppEnvironment.shared
            NSApp.servicesProvider = services
            NSUpdateDynamicServices()
            QuickEntryController.shared.model = env.model
            HotKeyCenter.shared.action = { QuickEntryController.shared.toggle() }
            HotKeyCenter.shared.register(HotKeyCombo.saved)
            ReminderScheduler.shared.start(model: env.model)
            DockPolicy.start()
            YouTrackBase.fillIfEmpty()
            ZoomKeyMonitor.start()
        }
        Log.shared.level = LogLevel(name: UserDefaults.standard.string(forKey: "logLevel") ?? "debug") ?? .debug
        Log.shared.info(.lifecycle, "launched", [
            "version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"),
            "pid": .int(Int(ProcessInfo.processInfo.processIdentifier)),
            "bundle": .string(Bundle.main.bundlePath),
        ])
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Links, .webloc and text files dropped on the Dock icon or opened with the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let model = AppEnvironment.shared.model
            let own = urls.filter { model.open(url: $0) }
            if !own.isEmpty { OpenWindow.open("main"); NSApp.activate(ignoringOtherApps: true) }
            let rest = urls.filter { $0.scheme != "totododo" }
            if !rest.isEmpty { ExternalInput.handle(urls: rest, model: model) }
        }
    }

    /// Clicking the Dock icon with no window open shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { OpenWindow.open("main") } }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironment.shared.runner.stop()
            AppEnvironment.shared.mcp?.stop()
        }
        Log.shared.info(.lifecycle, "terminating")
        Log.shared.flush()
    }
}
