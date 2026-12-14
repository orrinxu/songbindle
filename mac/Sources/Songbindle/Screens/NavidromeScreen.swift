import SwiftUI

/// Navidrome: download albums and playlists from the person's own server to
/// this computer (then Send copies them to the player), turn downloaded
/// playlists into player playlists, and send the player's plays back.
struct NavidromeScreen: View {
    @Environment(AppModel.self) private var model

    enum Tab: String, CaseIterable { case albums = "Albums", playlists = "Playlists", scrobbles = "Plays" }
    @ViewState private var tab: Tab = .albums
    @ViewState private var catalog: JSON = .null
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var query = ""
    @ViewState private var tickedAlbums: Set<String> = []
    @ViewState private var tickedPlaylists: Set<String> = []
    @ViewState private var status: JSON = .null
    @ViewState private var listeners: [(String, UUID)] = []
    @ViewState private var editing = false

    private var connected: Bool { model.settings["navidromeConnected"].bool }

    /// "ann · at home (http://192.168.1.10:4533)" — which address is in use.
    private var subtitle: String {
        let user = model.settings["navidromeUser"].string
        let server = catalog["server"].string
        switch catalog["via"].string {
        case "home": return "\(user) · at home (\(server))"
        case "away": return "\(user) · away from home (\(server))"
        default: return user
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Navidrome", subtitle: connected ? subtitle : nil) {
                if connected {
                    Picker("", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                        .pickerStyle(.segmented).fixedSize()
                    Button("Server…") { editing = true }
                }
            }
            if !connected {
                NavidromeConnectForm()
            } else {
                ErrorText(message: error)
                DownloadStatusBar(status: status)
                switch tab {
                case .albums: albums
                case .playlists: playlists
                case .scrobbles: NavidromePlays()
                }
            }
        }
        .padding(24)
        .sheet(isPresented: $editing) {
            VStack(alignment: .trailing) {
                NavidromeConnectForm()
                Button("Done") { editing = false; Task { await load() } }.padding([.horizontal, .bottom])
            }.frame(width: 620)
        }
        .task(id: connected) { if connected { await load() } }
        .onAppear { listen() }
        .onDisappear { for (e, id) in listeners { Core.shared.off(e, id) }; listeners = [] }
    }

    private func listen() {
        guard listeners.isEmpty else { return }
        listeners.append(("navidrome:progress", Core.shared.on("navidrome:progress") { status = $0[0] }))
        listeners.append(("navidrome:done", Core.shared.on("navidrome:done") { s in
            status = s[0]
            let r = s[0]["result"]
            if let e = s[0]["error"].stringOrNil {
                model.show(e)
            } else if r["cancelled"].bool || r["failed"].int > 0 {
                var bits = ["\(Fmt.plural(r["downloaded"].int, "song")) downloaded"]
                if r["failed"].int > 0 { bits.append("\(r["failed"].int) failed" + (r["errors"].strings.first.map { " (" + $0 + ")" } ?? "")) }
                model.show((r["cancelled"].bool ? "Download stopped: " : "Download finished with problems: ") + bits.joined(separator: ", ") + ". What did download is ticked in Music.")
            } else {
                var extra: [String] = []
                if r["present"].int > 0 { extra.append("\(r["present"].int) already on this Mac") }
                if r["sent"].int > 0 { extra.append("\(r["sent"].int) already on the player") }
                model.show("Downloaded \(Fmt.plural(r["downloaded"].int, "song"))" + (extra.isEmpty ? "" : " (" + extra.joined(separator: ", ") + ")") + ". They are ticked in Music: press Send to copy them to the player.")
            }
            model.library.drop(); model.changed()
            Task { await load() }
        }))
        Task { status = (try? await Core.shared.call("NavidromeDownloadStatus")) ?? .null }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            catalog = try await Core.shared.call("NavidromeBrowse")
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var running: Bool { ["download", "cover"].contains(status["phase"].string) }

    private func download(albums: [String], playlists: [String]) {
        run(model) {
            status = ["phase": "download"]
            do {
                try await Core.shared.call("NavidromeDownloadStart", JSON(albums), JSON(playlists))
            } catch {
                status = (try? await Core.shared.call("NavidromeDownloadStatus")) ?? .null
                throw error
            }
            tickedAlbums = []
            tickedPlaylists = []
        }
    }

    // MARK: Albums

    private var filteredAlbums: [JSON] {
        let all = catalog["albums"].array
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { $0["name"].string.localizedCaseInsensitiveContains(q) || $0["artist"].string.localizedCaseInsensitiveContains(q) }
    }

    private var albums: some View {
        let downloaded = Set(catalog["downloaded"].strings)
        let sent = Set(catalog["sent"].strings)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Find an album or artist", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                Text(Fmt.plural(filteredAlbums.count, "album")).foregroundStyle(.secondary)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Reload") { Task { await load() } }
                Button("Download \(tickedAlbums.isEmpty ? "" : Fmt.plural(tickedAlbums.count, "album"))") {
                    download(albums: Array(tickedAlbums), playlists: [])
                }
                .buttonStyle(.borderedProminent).tint(.brandDeep)
                .disabled(tickedAlbums.isEmpty || running)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 16)], spacing: 18) {
                    ForEach(filteredAlbums, id: \.self) { al in
                        AlbumTile(album: al, ticked: tickedAlbums.contains(al["id"].string), downloaded: downloaded.contains(al["id"].string), sent: sent.contains(al["id"].string)) {
                            let id = al["id"].string
                            if tickedAlbums.contains(id) { tickedAlbums.remove(id) } else { tickedAlbums.insert(id) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: Playlists

    private var playlists: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Note("Downloading a playlist fetches its songs and remembers its order. After Send has copied the songs, “Make player playlists” turns each one into a playlist on the player.")
                Spacer()
                Button("Make player playlists") {
                    run(model) {
                        guard !model.root.isEmpty else { throw CoreError(message: "Connect the player first.") }
                        let res = try await Core.shared.call("NavidromePlaylistsToPlayer", JSON(model.root))
                        let lines = res.array.map { "\($0["name"].string): \($0["tracks"].int) on the player" + ($0["missing"].int > 0 ? ", \($0["missing"].int) not sent yet" : "") }
                        model.show(lines.isEmpty ? "No downloaded playlists yet." : lines.joined(separator: " · ") + ". They go to the player with the next Send.")
                        model.library.drop(); model.changed()
                    }
                }
                Button("Download \(tickedPlaylists.isEmpty ? "" : Fmt.plural(tickedPlaylists.count, "playlist"))") {
                    download(albums: [], playlists: Array(tickedPlaylists))
                }
                .buttonStyle(.borderedProminent).tint(.brandDeep)
                .disabled(tickedPlaylists.isEmpty || running)
            }
            Table(catalog["playlists"].array) {
                TableColumn("") { (p: JSON) in
                    Toggle("", isOn: Binding(
                        get: { tickedPlaylists.contains(p["id"].string) },
                        set: { on in if on { tickedPlaylists.insert(p["id"].string) } else { tickedPlaylists.remove(p["id"].string) } }
                    )).labelsHidden()
                }.width(28)
                TableColumn("Name") { (p: JSON) in Text(p["name"].string) }
                TableColumn("Songs") { (p: JSON) in Text(Fmt.count(p["songCount"].int)).monospacedDigit() }.width(70)
                TableColumn("Length") { (p: JSON) in Text(Fmt.duration(p["duration"].int)).monospacedDigit() }.width(80)
                TableColumn("Owner") { (p: JSON) in Text(p["owner"].string).foregroundStyle(.secondary) }.width(120)
            }
        }
    }
}

extension JSON: Identifiable {
    /// Rows from the engine use their "id" (or "root", "rel", "path") as identity.
    var id: String {
        for k in ["id", "root", "rel", "path", "key"] { if let s = self[k].stringOrNil, !s.isEmpty { return s } }
        return description
    }
}

private struct AlbumTile: View {
    let album: JSON
    let ticked: Bool
    let downloaded: Bool
    var sent = false
    let toggle: () -> Void
    @ViewState private var cover = ""

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    RemoteImage(source: cover)
                        .frame(width: 150, height: 150).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ticked ? Color.brand : .clear, lineWidth: 3))
                    if ticked || downloaded {
                        Image(systemName: ticked ? "checkmark.circle.fill" : sent ? "ipod" : "arrow.down.circle.fill")
                            .font(.title2).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, ticked ? Color.brandDeep : Color.secondary)
                            .padding(6)
                    }
                }
                Text(album["name"].string).font(.callout.weight(.medium)).lineLimit(1)
                Text(album["artist"].string + (album["year"].int > 0 ? " · \(album["year"].int)" : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(Fmt.plural(album["songCount"].int, "song") + (sent ? " · on the player" : downloaded ? " · downloaded" : "")).font(.caption2).foregroundStyle(.tertiary)
            }
            .frame(width: 150)
        }
        .buttonStyle(.plain)
        .task(id: album["coverArt"].string) {
            let art = album["coverArt"].string
            guard !art.isEmpty else { return }
            cover = (try? await Core.shared.call("NavidromeCoverURL", JSON(art), JSON(300)).string) ?? ""
        }
    }
}

private struct DownloadStatusBar: View {
    @Environment(AppModel.self) private var model
    let status: JSON
    var body: some View {
        let phase = status["phase"].string
        if phase == "download" || phase == "cover" {
            let p = status["progress"]
            HStack(spacing: 12) {
                ProgressView(value: p["bytesTotal"].double > 0 ? min(1, p["bytesDone"].double / p["bytesTotal"].double) : 0)
                    .frame(maxWidth: 260)
                Text(phase == "cover" ? "Fetching covers…" : "Downloading \(p["filesDone"].int + 1) of \(p["filesTotal"].int): \(p["file"].string)")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button("Stop") { run(model) { try await Core.shared.call("NavidromeDownloadCancel") } }
            }
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// The plays in the player's .scrobbler.log, sent to Navidrome.
private struct NavidromePlays: View {
    @Environment(AppModel.self) private var model
    @ViewState private var logs: [JSON] = []
    @ViewState private var result: JSON = .null
    @ViewState private var sending = false
    @ViewState private var progress: JSON = .null
    @ViewState private var token: UUID?
    @ViewState private var sendingRoot = ""

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            Note("With the scrobbler mod installed, the player writes what you listen to in .scrobbler.log. Songbindle finds each song on your server and records the play at the time you listened. Plays already sent are never sent twice, so you can press Send whenever you connect the player.")
            if logs.isEmpty {
                ContentUnavailableView("No scrobbler log", systemImage: "list.bullet.rectangle", description: Text("No connected storage has a .scrobbler.log at its root."))
            }
            ForEach(logs) { l in
                GroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.storages.first { $0["root"].string == l["root"].string }.map(AppModel.storageName) ?? l["root"].string).font(.headline)
                            Text("\(Fmt.plural(l["plays"].int, "listened play")), \(l["skipped"].int) skipped").foregroundStyle(.secondary)
                            ErrorText(message: l["error"].stringOrNil)
                        }
                        Spacer()
                        if sending, sendingRoot == l["root"].string, !progress.isNull {
                            ProgressView(value: progress["total"].double > 0 ? progress["done"].double / progress["total"].double : 0).frame(width: 140)
                        }
                        Button("Send to Navidrome") { send(l["root"].string) }
                            .buttonStyle(.borderedProminent).tint(.brandDeep)
                            .disabled(sending || l["plays"].int == 0)
                    }.padding(6)
                }
            }
            if !result.isNull {
                GroupBox("Last send") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(Fmt.plural(result["sent"].int, "play")) recorded, \(result["already"].int) sent before, \(result["unmatched"].int) not found on the server, \(result["failed"].int) failed.")
                        ForEach(result["examples"].strings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.storages) { logs = (try? await Core.shared.call("ScrobbleLogs").array) ?? [] }
        .onAppear { token = Core.shared.on("navidrome:scrobble") { progress = $0[0] } }
        .onDisappear { if let token { Core.shared.off("navidrome:scrobble", token) } }
    }

    private func send(_ root: String) {
        sending = true
        sendingRoot = root
        progress = .null
        Task {
            defer { sending = false }
            do { result = try await Core.shared.call("NavidromeScrobbleSend", JSON(root)) } catch { model.show(error) }
        }
    }
}

/// Address, user name and password; also used in Settings.
struct NavidromeConnectForm: View {
    @Environment(AppModel.self) private var model
    @ViewState private var url = ""
    @ViewState private var remote = ""
    @ViewState private var user = ""
    @ViewState private var password = ""
    @ViewState private var dir = ""
    @ViewState private var busy = false
    @ViewState private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("At home", text: $url, prompt: Text("http://192.168.1.10:4533"))
                TextField("Away from home", text: $remote, prompt: Text("http://100.101.102.103:4533 (Tailscale)"))
                TextField("User name", text: $user)
                SecureField("Password", text: $password, prompt: Text(model.settings["navidromeConnected"].bool ? "Saved (type to change)" : ""))
                HStack {
                    TextField("Download folder", text: $dir, prompt: Text("~/Music/Songbindle Navidrome"))
                    Button("Choose…") {
                        let p = NSOpenPanel()
                        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                        if p.runModal() == .OK, let u = p.url { dir = u.path }
                    }
                }
            } header: {
                Text("Your Navidrome server")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Songbindle tries the home address first and, if it does not answer within two seconds, the away address (for example your server’s Tailscale IP or MagicDNS name, with Tailscale running on this Mac). Either can be left empty.")
                    Text("Songbindle signs in with a salted token, so the password is never sent over the network. It is saved on this Mac in Songbindle’s settings file. Songs download into the folder above, which becomes one of your music folders; Send then copies them to the player.")
                    ErrorText(message: error)
                }.font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if model.settings["navidromeConnected"].bool {
                    Button("Disconnect") {
                        run(model) { model.settings = try await Core.shared.call("NavidromeDisconnect") }
                    }
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(model.settings["navidromeConnected"].bool ? "Save" : "Connect") { connect() }
                    .buttonStyle(.borderedProminent).tint(.brandDeep)
                    .disabled(busy || (url.isEmpty && remote.isEmpty) || user.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 620)
        .onAppear {
            url = model.settings["navidromeUrl"].string
            remote = model.settings["navidromeRemoteUrl"].string
            user = model.settings["navidromeUser"].string
            dir = model.settings["navidromeDir"].string
        }
    }

    private func connect() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let expanded = (dir as NSString).expandingTildeInPath
                model.settings = try await Core.shared.call("NavidromeConnect", JSON(url), JSON(remote), JSON(user), JSON(password), JSON(expanded))
                password = ""
                model.library.drop(); model.changed()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
