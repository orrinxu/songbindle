import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.screen }, set: { if let s = $0 { model.screen = s } })) {
                Section {
                    ForEach(Screen.sidebar) { s in
                        Label(s.label, systemImage: s.symbol).tag(s)
                    }
                }
                Section("Storage") {
                    StoragePicker()
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
            .themed(\.sidebar)
            .safeAreaInset(edge: .bottom) {
                Text("Songbindle \(model.info["version"].string)")
                    .font(.caption).foregroundStyle(.tertiary).padding(8)
            }
        } detail: {
            Group {
                if let fatal = model.fatal {
                    ContentUnavailableView("Songbindle could not start", systemImage: "exclamationmark.triangle", description: Text(fatal))
                } else if !model.ready {
                    ProgressView("Looking for your player…")
                } else {
                    detail
                }
            }
            // minHeight 0: a screen taller than the window scrolls or is cut,
            // it never stretches the window's layout.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .themed()
            .clipped()
            .safeAreaInset(edge: .bottom, spacing: 0) { PreviewBar() }
            .inspector(isPresented: Binding(get: { model.inspect != nil }, set: { if !$0 { model.inspect = nil } })) {
                DetailPanel()
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SendButton() }
        }
        .onChange(of: model.screen) { _, _ in model.inspect = nil; model.showSend = false }
        .overlay(alignment: .bottom) { ToastView() }
        .tint(Color.brandDeep)
        .themedFont()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.ready { Task { await model.refreshStorages() } }
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.screen {
        case .music: MusicScreen()
        case .playlists: PlaylistsScreen()
        case .lyrics: LyricsScreen()
        case .navidrome: NavidromeScreen()
        case .settings: SettingsScreen()
        case .changes: ChangesScreen()
        }
    }
}

/// The storages of the connected player, to choose which one the screens work on.
struct StoragePicker: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.storages.isEmpty {
            Text("No player found").foregroundStyle(.secondary)
        }
        ForEach(model.storages, id: \.self) { s in
            let on = s["root"].string == model.root
            HStack(spacing: 8) {
                Button {
                    model.root = s["root"].string
                } label: {
                    HStack {
                        Image(systemName: s["kind"].string == "microsd" ? "sdcard" : "internaldrive")
                            .foregroundStyle(on ? Color.brandDeep : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(AppModel.storageName(s)).fontWeight(on ? .semibold : .regular)
                            Text("\(Fmt.bytes(s["freeBytes"].int64)) free").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { model.eject(s) } label: { Image(systemName: "eject.fill") }
                    .buttonStyle(.borderless)
                    .help("Eject \(AppModel.storageName(s)) so you can unplug it")
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(on ? Color.brand.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let t = model.toast {
            HStack(spacing: 10) {
                Text(t).textSelection(.enabled)
                Button { model.toast = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 6)
            .padding(.bottom, 18)
            .task(id: t) {
                try? await Task.sleep(for: .seconds(8))
                if model.toast == t { model.toast = nil }
            }
        }
    }
}

/// The toolbar's Send button: what is waiting to go, and the full panel in a popover.
struct SendButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let lib = model.library
        let n = lib.isLoaded && lib.key == model.root ? lib.count(lib.tracks).send : 0
        let pls = model.pendingFor == model.root ? model.pendingPlaylists.count : 0
        let text = model.current == nil ? "No player"
            : n > 0 ? "Send \(Fmt.plural(n, "song"))" + (pls > 0 ? " + \(pls)" : "")
            : pls > 0 ? "Send \(Fmt.plural(pls, "playlist"))" : "Player"
        Button { model.showSend.toggle() } label: {
            Label(text, systemImage: n + pls > 0 ? "arrow.up.circle.fill" : "externaldrive")
                .labelStyle(.titleAndIcon)
        }
        .help("Free space, what is going to the player, and Send")
        .popover(isPresented: $model.showSend, arrowEdge: .bottom) {
            BundlePanel().frame(width: 340, height: 560)
        }
    }
}
