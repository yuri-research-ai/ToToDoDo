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
    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.shared.level = LogLevel(name: UserDefaults.standard.string(forKey: "logLevel") ?? "debug") ?? .debug
        Log.shared.info(.lifecycle, "launched", [
            "version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"),
            "pid": .int(Int(ProcessInfo.processInfo.processIdentifier)),
            "bundle": .string(Bundle.main.bundlePath),
        ])
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironment.shared.runner.stop()
            AppEnvironment.shared.mcp?.stop()
        }
        Log.shared.info(.lifecycle, "terminating")
        Log.shared.flush()
    }
}
