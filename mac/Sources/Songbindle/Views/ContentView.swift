import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var showBundle = true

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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) { PreviewBar() }
            .inspector(isPresented: $showBundle) {
                BundlePanel()
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showBundle.toggle() } label: { Label("Going to the player", systemImage: "sidebar.right") }
                    .help("Show or hide what is going to the player")
            }
        }
        .overlay(alignment: .bottom) { ToastView() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.ready { Task { await model.refreshStorages() } }
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.screen {
        case .music: MusicScreen()
        case .playlists: PlaylistsScreen()
        case .lyrics: LyricsScreen()
        case .player: PlayerScreen()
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
