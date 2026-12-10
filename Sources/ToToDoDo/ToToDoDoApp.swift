import AppKit
import Core
import SwiftUI

struct ToToDoDoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var updates = UpdateController()

    var body: some Scene {
        Window("ToToDoDo", id: "main") {
            MainView()
                .environmentObject(updates)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 1000, height: 680)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(updates)
        } label: {
            Image(systemName: "checklist")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(updates)
        }
    }
}

struct MainView: View {
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        ContentUnavailableView("Пока пусто", systemImage: "checklist", description: Text("Задачи появятся здесь"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) { UpdateBanner() }
            }
    }
}

struct UpdateBanner: View {
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        if let v = updates.readyVersion {
            HStack {
                Image(systemName: "arrow.down.circle")
                Text("Обновление \(v) готово")
                Spacer()
                Button("Перезапустить") { updates.restartToUpdate() }
                    .buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.blue.opacity(0.08))
        }
        if let v = updates.justUpdatedTo {
            HStack {
                Image(systemName: "checkmark.seal")
                Text("Обновлено до \(v)")
                Link("Что нового", destination: UpdateController.changelogURL)
                Spacer()
                Button { updates.justUpdatedTo = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.green.opacity(0.08))
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var updates: UpdateController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            UpdateBanner()
            Button("Открыть ToToDoDo") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider()
            Button("Выйти") { NSApp.terminate(nil) }
        }
        .padding(10)
        .frame(width: 300)
    }
}
