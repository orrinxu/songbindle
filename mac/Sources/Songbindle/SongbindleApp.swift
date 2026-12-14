import AppKit
import SwiftUI

@main
struct SongbindleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var model = AppModel()

    var body: some Scene {
        WindowGroup("Songbindle", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1080, minHeight: 640)
                .task { await model.start() }
        }
        .defaultSize(width: 1280, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .sidebar) {
                Button("Look for the player again") { Task { await model.refreshStorages() } }
                    .keyboardShortcut("r", modifiers: [.command])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.screen = .settings }.keyboardShortcut(",", modifiers: [.command])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Core.shared.stop() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started from the command line (swift run) the process is not a bundle: make it a regular app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
