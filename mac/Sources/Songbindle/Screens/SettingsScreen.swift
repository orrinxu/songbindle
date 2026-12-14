import AppKit
import SwiftUI

/// The player colour names and swatches (Sony's names are not used).
enum DeviceColour {
    static let all: [(key: String, name: String, color: Color)] = [
        ("black", "Grayish black", Color(red: 0x3d / 255, green: 0x44 / 255, blue: 0x4b / 255)),
        ("blue", "Moonlit blue", Color(red: 0x4a / 255, green: 0x5f / 255, blue: 0x7a / 255)),
        ("red", "Twilight red", Color(red: 0x9a / 255, green: 0x4a / 255, blue: 0x52 / 255)),
        ("green", "Ash green", Color(red: 0x6f / 255, green: 0x85 / 255, blue: 0x74 / 255)),
        ("white", "White", Color(red: 0xe8 / 255, green: 0xea / 255, blue: 0xea / 255)),
    ]
    static func color(_ key: String) -> Color { all.first { $0.key == key }?.color ?? all[0].color }
}

/// The text shown wherever online lookups are explained.
let privacyText = "Only the artist, album and track names, and the length of the track when it can be read, are sent to LRCLIB (lyrics) and to MusicBrainz and the Cover Art Archive (cover art). No audio, no file, no folder path and no account. Songbindle identifies itself as “Songbindle/version” with its project page. Answers, including “not found”, are kept on this computer for about 30 days."

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            AppearanceSection()
            LibraryFoldersSection()
            NavidromeSection()
            WhenYouSendSection()
            OnlineSection()
            PlayerDrawingSection()
            LastFMSection()
            ScrobbleSection()
            SpotifySection()
            PlayerExtrasSection()
            Section("Settings file") {
                HStack {
                    Note("Your settings, rules and playlists are kept in Songbindle’s settings folder on this Mac. Keys, secrets and passwords never leave it except to the service they belong to.")
                    Spacer()
                    Button("Show in Finder") { run(model) { try await Core.shared.call("OpenSettingsFolder") } }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .task { await model.reloadSettings() }
    }
}

/// Saves a change to the settings. SaveSettings always needs the colour and model.
@MainActor
func saveSettings(_ model: AppModel, _ extra: [String: JSON], ok: String = "Saved.") async -> Bool {
    var input: [String: JSON] = ["deviceColor": model.settings["deviceColor"], "deviceModel": model.settings["deviceModel"]]
    for (k, v) in extra { input[k] = v }
    // Shown at once, so a toggle does not flick back while it is saved.
    let before = model.settings
    var shown = before.object
    for (k, v) in extra { shown[k] = v }
    model.settings = .object(shown)
    do {
        model.settings = try await Core.shared.call("SaveSettings", .object(input))
        model.show(ok)
        return true
    } catch {
        model.settings = before
        model.show(error)
        return false
    }
}

private struct LibraryFoldersSection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var typed = ""

    var body: some View {
        Section {
            let libs = model.settings["libraryFolders"].array
            if libs.isEmpty { Text("No folders yet.").foregroundStyle(.secondary) }
            ForEach(libs, id: \.self) { f in
                HStack {
                    Image(systemName: f["ok"].bool ? "folder.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(f["ok"].bool ? Color.brandDeep : Color.warn)
                    Text(f["path"].string).font(.body.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if !f["ok"].bool { Text("Not found").font(.caption).foregroundStyle(Color.warn) }
                    if f["path"].string == model.settings["navidromeDir"].string { Text("Navidrome downloads").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Show") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: f["path"].string) }.disabled(!f["ok"].bool)
                    Button("Remove") { change { try await Core.shared.call("RemoveLibraryFolder", f["path"]) } }
                }
            }
            HStack {
                Button("Add folder…") { change { try await Core.shared.call("AddLibraryFolder") } }
                TextField("", text: $typed, prompt: Text("or type a path, e.g. /Volumes/Music"))
                    .onSubmit(addTyped)
                Button("Add", action: addTyped).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Music folders on this Mac")
        } footer: {
            Note("Songs you tick are copied from these folders to the player, keeping the folders below them: ~/Music/Radiohead/OK Computer/01.flac goes to MUSIC/Radiohead/OK Computer/01.flac. Nothing is changed in these folders.")
        }
    }

    private func addTyped() {
        let path = (typed.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        guard !path.isEmpty else { return }
        change {
            try await Core.shared.call("AddLibraryFolderPath", JSON(path))
            typed = ""
        }
    }

    private func change(_ work: @escaping () async throws -> Void) {
        run(model) {
            try await work()
            await model.reloadSettings()
            model.library.drop(); model.changed()
        }
    }
}

private struct NavidromeSection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var editing = false
    var body: some View {
        Section {
            if model.settings["navidromeConnected"].bool {
                LabeledContent("Server") {
                    VStack(alignment: .trailing) {
                        if !model.settings["navidromeUrl"].string.isEmpty { Text("Home: " + model.settings["navidromeUrl"].string) }
                        if !model.settings["navidromeRemoteUrl"].string.isEmpty { Text("Away: " + model.settings["navidromeRemoteUrl"].string) }
                    }.textSelection(.enabled)
                }
                LabeledContent("User", value: model.settings["navidromeUser"].string)
                LabeledContent("Downloads go to", value: model.settings["navidromeDir"].string)
                Toggle(isOn: Binding(
                    get: { model.settings["navidromeCleanup"].bool },
                    set: { on in Task { _ = await saveSettings(model, ["navidromeCleanup": .bool(on)], ok: on ? "Downloads will be removed from this Mac once they are on the player." : "Downloads stay on this Mac.") } }
                )) {
                    Text("Remove downloads from this Mac once they are on the player")
                    Text("After each Send, songs that reached the player are deleted from the download folder (only when the player’s record confirms the copy). They stay on the player, even with “Remove from the player what is no longer on this Mac” on, and are not downloaded again. To put them on a second storage, turn this off first.")
                }
            } else {
                Text("Not connected.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(model.settings["navidromeConnected"].bool ? "Change…" : "Connect…") { editing = true }
            }
        } header: {
            Text("Navidrome")
        }
        .sheet(isPresented: $editing) {
            VStack(alignment: .trailing) {
                NavidromeConnectForm()
                Button("Done") { editing = false }.padding([.horizontal, .bottom])
            }.frame(width: 620)
        }
    }
}

private struct WhenYouSendSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Section("When you send") {
            toggle("syncRemove", "Remove from the player what is no longer on this Mac", "Off is the safe choice. You are always asked before anything is removed.", fallback: false)
            toggle("syncArt", "Copy album art", "cover.jpg, folder.jpg and *.png that sit next to the songs.", fallback: true)
            toggle("embedArt", "Embed cover art in copies on the player", "The A55 is reported to show only art inside the file (baseline JPEG or non-interlaced PNG), not cover.jpg; this is not confirmed by Sony. Only the copies on the player are changed, never the files on this Mac.", fallback: true)
        }
    }

    private func toggle(_ key: String, _ title: String, _ detail: String, fallback: Bool) -> some View {
        Toggle(isOn: Binding(
            get: { model.settings[key].isNull ? fallback : model.settings[key].bool },
            set: { on in Task { _ = await saveSettings(model, [key: .bool(on)]) } }
        )) {
            Text(title)
            Text(detail)
        }
    }
}

private struct OnlineSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.settings["onlineLookups"].bool },
                set: { on in Task { _ = await saveSettings(model, ["onlineLookups": .bool(on)], ok: on ? "Online lookups are on." : "Online lookups are off.") } }
            )) {
                Text("Allow lyrics and covers to be looked up online")
                Text("Off by default. " + privacyText)
            }
        } header: {
            Text("Online lookups")
        } footer: {
            Note(model.settings["onlineLookups"].bool ? "On: Lyrics and covers may ask the online services when you press Fetch." : "Off: nothing is sent anywhere.")
        }
    }
}

private struct PlayerDrawingSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Section {
            Picker("Colour", selection: Binding(
                get: { model.settings["deviceColor"].string },
                set: { c in
                    Task { _ = await saveSettings(model, ["deviceColor": .string(c)], ok: "Saved.") }
                }
            )) {
                ForEach(DeviceColour.all, id: \.key) { c in
                    HStack {
                        Image(systemName: "circle.fill").foregroundStyle(c.color)
                        Text(c.name)
                    }.tag(c.key)
                }
            }
        } header: {
            Text("Player drawing")
        } footer: {
            let det = model.current?["model"]
            Note((det?["known"].bool == true ? "Detected on this player: \(det?["name"].string ?? "")." : "Nothing on this player names its model, so the generic A50-series drawing is used.") + " Songbindle works with the Sony NW-A50 series (A55, A56, A57) only.")
        }
    }
}

private struct LastFMSection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var key = ""
    var body: some View {
        let set = model.settings["lastfmKeySet"].bool
        Section {
            HStack {
                SecureField("API key", text: $key, prompt: Text(set ? "Saved key ends …" + model.settings["lastfmKeyTail"].string : "Paste your Last.fm API key"))
                Button("Save key") {
                    Task { if await saveSettings(model, ["lastfmKey": .string(key.trimmingCharacters(in: .whitespaces))], ok: "Last.fm key saved on this Mac.") { key = "" } }
                }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Test") {
                    Task {
                        let r = (try? await Core.shared.call("TestLastFMKey", JSON(key))) ?? .null
                        model.show(r["message"].string)
                    }
                }.disabled(!set && key.isEmpty)
                Button("Remove") { Task { _ = await saveSettings(model, ["clearLastfmKey": true], ok: "Last.fm key removed.") } }.disabled(!set)
            }
        } header: {
            Text("Last.fm")
        } footer: {
            Note("Playlists from a song list use this (only with the Last.fm engine), and so does sending plays. Make a key at last.fm/api and paste it here; Songbindle ships none. Taste playlists use Last.fm’s similar-artists data, which Last.fm’s API terms reserve for Pro subscribers. For song-list playlists only artist names are sent; sending plays (below) also sends each song’s title, album, track number, length and when you played it.")
        }
    }
}

private struct ScrobbleSection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var secret = ""
    @ViewState private var started = false
    var body: some View {
        let s = model.settings
        let canConnect = s["lastfmKeySet"].bool && s["lastfmSecretSet"].bool
        Section {
            HStack {
                SecureField("Shared secret", text: $secret, prompt: Text(s["lastfmSecretSet"].bool ? "Saved secret" : "Paste the shared secret"))
                Button("Save secret") {
                    Task { if await saveSettings(model, ["lastfmSecret": .string(secret.trimmingCharacters(in: .whitespaces))], ok: "Shared secret saved on this Mac.") { secret = "" } }
                }.disabled(secret.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove") { Task { _ = await saveSettings(model, ["clearLastfmSecret": true], ok: "Shared secret and sign-in removed.") } }
                    .disabled(!s["lastfmSecretSet"].bool)
            }
            HStack {
                Text(s["lastfmConnected"].bool ? "Connected as \(s["lastfmUser"].string)" : "Not connected").foregroundStyle(.secondary)
                Spacer()
                Button(s["lastfmConnected"].bool ? "Connect again" : "Connect Last.fm") {
                    run(model) {
                        try await Core.shared.call("LastFMConnectStart")
                        started = true
                        model.show("Last.fm opened in your browser: approve Songbindle there, then press “I’ve approved it”.")
                    }
                }.disabled(!canConnect)
                if started {
                    Button("I’ve approved it") {
                        run(model) {
                            model.settings = try await Core.shared.call("LastFMConnectFinish")
                            started = false
                            model.show("Connected to Last.fm.")
                        }
                    }.buttonStyle(.borderedProminent).tint(.brandDeep)
                }
                Button("Disconnect") { run(model) { model.settings = try await Core.shared.call("LastFMDisconnect") } }
                    .disabled(!s["lastfmConnected"].bool)
            }
        } header: {
            Text("Send plays to Last.fm (scrobbling)")
        } footer: {
            Note("Optional, for players running the scrobbler mod. This needs the shared secret of your Last.fm API account, because submitting plays is signed on your behalf. " + (canConnect ? "" : "Save the API key (above) and the shared secret first. ") + "Plays are sent in batches of 50: artist, title, album, track number, length and the time played, nothing else.")
        }
    }
}

private struct SpotifySection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var clientID = ""
    @ViewState private var connecting = false
    var body: some View {
        let s = model.settings
        Section {
            LabeledContent("1. Create an app") {
                Button("Open the Spotify dashboard") { NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!) }
            }
            LabeledContent("2. Redirect URI, exactly") {
                HStack {
                    Text(s["spotifyRedirect"].string).font(.body.monospaced()).textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(s["spotifyRedirect"].string, forType: .string)
                        model.show("Redirect URI copied.")
                    }
                }
            }
            HStack {
                TextField("3. Client ID", text: $clientID, prompt: Text(s["spotifyIdSet"].bool ? "Saved ID ends …" + s["spotifyIdTail"].string : "Paste your Spotify Client ID"))
                Button("Save ID") {
                    Task { if await saveSettings(model, ["spotifyClientId": .string(clientID.trimmingCharacters(in: .whitespaces))], ok: "Spotify client ID saved on this Mac.") { clientID = "" } }
                }.disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove") { Task { _ = await saveSettings(model, ["spotifyClientId": ""], ok: "Spotify client ID and sign-in removed.") } }
                    .disabled(!s["spotifyIdSet"].bool)
            }
            HStack {
                Text(s["spotifyConnected"].bool ? "Connected" : "Not connected").foregroundStyle(.secondary)
                Spacer()
                if connecting {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { run(model) { try await Core.shared.call("SpotifyCancel") } }
                }
                Button(s["spotifyConnected"].bool ? "Connect again" : "Connect Spotify") {
                    connecting = true
                    model.show("Spotify opened in your browser: approve Songbindle there.")
                    Task {
                        defer { connecting = false }
                        do {
                            let before = model.settings["spotifyConnected"].bool
                            let r = try await Core.shared.call("SpotifyConnect")
                            model.settings = r
                            model.show(!r["spotifyConnected"].bool ? "The sign-in was cancelled." : before ? "Spotify sign-in finished (or was cancelled); you are connected." : "Connected to Spotify.")
                        } catch { model.show(error) }
                    }
                }.disabled(!s["spotifyIdSet"].bool || connecting)
                Button("Disconnect") { run(model) { model.settings = try await Core.shared.call("SpotifyDisconnect") } }
                    .disabled(!s["spotifyConnected"].bool)
            }
        } header: {
            Text("Spotify playlist links")
        } footer: {
            Note("Optional. Lets “Paste a song list” read a link to one of your own Spotify playlists and build it from the music you own. Spotify asks for a Premium account and a client ID of your own (tick Web API when you create the app; the client secret is not needed). Songbindle can only read your playlists; no music is downloaded.")
        }
    }
}

/// The scrobbler mod's Last.fm log, and the mods Songbindle can describe.
private struct PlayerExtrasSection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var logs: [JSON] = []
    @ViewState private var showMods = false

    var body: some View {
        Section("Player extras") {
            ForEach(logs, id: \.self) { ScrobbleLogCard(log: $0) }
            if logs.isEmpty {
                Text("No scrobbler log on the player. If you install the scrobbler mod, its plays can be sent to Last.fm from here.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            LabeledContent("Mods for the A55") {
                Button("What they are, and which are installed…") { showMods = true }
            }
        }
        .task(id: "\(model.root)|\(model.generation)") { logs = (try? await Core.shared.call("ScrobbleLogs").array) ?? [] }
        .sheet(isPresented: $showMods) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Mods").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Done") { showMods = false }.keyboardShortcut(.defaultAction)
                }
                ModsView()
            }
            .padding(20)
            .frame(width: 780, height: 640)
        }
    }
}

/// Theme and light / dark.
private struct AppearanceSection: View {
    @Bindable private var store = ThemeStore.shared
    var body: some View {
        Section {
            Picker("Appearance", selection: $store.appearance) {
                ForEach(ThemeStore.Appearance.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                ForEach(Theme.allCases) { t in ThemeCard(theme: t, on: store.theme == t) { store.theme = t } }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Appearance")
        } footer: {
            Note("System follows your Mac’s light or dark setting.")
        }
    }
}

private struct ThemeCard: View {
    let theme: Theme
    let on: Bool
    let pick: () -> Void
    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom) {
                    swatches(previewPalette)
                    Spacer(minLength: 4)
                    Text("Aa").font(.title2.weight(.semibold))
                }
                Text(theme.name).font(.callout.weight(.semibold))
                Text(theme.blurb + " Type: " + theme.fontName + ".").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .fontDesign(theme.fontDesign).fontWidth(theme.fontWidth).fontWeight(theme.fontWeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Color.brandDeep : Color.secondary.opacity(0.25), lineWidth: on ? 2.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var previewPalette: [Color] {
        switch theme {
        case .songbindle: [.hex(0xFFFFFF), .hex(0x146350), .hex(0x4FC79A), .hex(0xC8452A)]
        case .graphite: [.hex(0x1B1C1F), .hex(0x2C2D32), .hex(0xFF6B1A), .hex(0x5DB07F)]
        case .native: [.hex(0xFFFFFF), .hex(0xECECED), .accentColor, .hex(0x30A14E)]
        case .shop: [.hex(0xFBFAF7), .hex(0x111111), .hex(0xE23D28), .hex(0x2F7D52)]
        case .cover: [.hex(0xF5F4F2), .hex(0x2F4A5C), .hex(0xB9770E), .hex(0x6C3483)]
        case .streaming: [.hex(0x121212), .hex(0x000000), .hex(0x1ED760), .hex(0x6EA8FF)]
        }
    }

    private func swatches(_ cs: [Color]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(cs.enumerated()), id: \.offset) { _, c in
                RoundedRectangle(cornerRadius: 5).fill(c).frame(width: 26, height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12)))
            }
        }
    }
}
