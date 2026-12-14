import SwiftUI

/// Navidrome: download albums and playlists from the person's own server to
/// this computer (then Send copies them to the player), turn downloaded
/// playlists into player playlists, and send the player's plays back.
struct NavidromeScreen: View {
    @Environment(AppModel.self) private var model

    enum Tab: String, CaseIterable { case albums = "Albums", playlists = "Playlists", scrobbles = "Plays" }
    @ViewState private var tab: Tab = .albums
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var query = ""
    @ViewState private var chosenPlaylist: String?
    enum Shelf: String, CaseIterable {
        case all = "All albums", frequent = "Most played", recent = "Played lately", newest = "Added lately", starred = "Starred", highest = "Top rated", random = "Random"
        var kind: String { "\(self)" }
    }
    @ViewState private var shelf: Shelf = .all
    @ViewState private var shelfAlbums: [JSON] = []
    @ViewState private var shelfLoading = false
    @ViewState private var status: JSON = .null
    @ViewState private var listeners: [(String, UUID)] = []
    @ViewState private var editing = false

    private var connected: Bool { model.settings["navidromeConnected"].bool }
    private var nd: NavidromeState { model.navidrome }
    private var catalog: JSON { model.navidrome.catalog }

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
            model.navidrome.catalog = try await Core.shared.call("NavidromeBrowse")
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
            if albums.isEmpty == false { nd.albums.subtract(albums) }
            if playlists.isEmpty == false { nd.playlists.subtract(playlists) }
        }
    }

    // MARK: Albums

    private var filteredAlbums: [JSON] {
        let all = shelf == .all ? catalog["albums"].array : shelfAlbums
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { $0["name"].string.localizedCaseInsensitiveContains(q) || $0["artist"].string.localizedCaseInsensitiveContains(q) }
    }

    private var albums: some View {
        let downloaded = Set(catalog["downloaded"].strings)
        let sent = Set(catalog["sent"].strings)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Show", selection: $shelf) { ForEach(Shelf.allCases, id: \.self) { Text($0.rawValue) } }
                    .fixedSize()
                TextField("Find an album or artist", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Text(Fmt.plural(filteredAlbums.count, "album")).foregroundStyle(.secondary)
                Spacer()
                if loading || shelfLoading { ProgressView().controlSize(.small) }
                Button("Reload") { Task { await load(); await loadShelf() } }
                if shelf != .all, !filteredAlbums.isEmpty {
                    Button("Add all \(filteredAlbums.count)") { nd.albums.formUnion(filteredAlbums.map { $0["id"].string }) }
                        .help("Put every album in this list on the download list")
                }
                if !nd.albums.isEmpty { Button("Clear list") { nd.albums = [] } }
                Button(nd.albums.isEmpty ? "Download" : "Download \(Fmt.plural(nd.albums.count, "album"))") {
                    download(albums: Array(nd.albums), playlists: [])
                }
                .buttonStyle(.borderedProminent).tint(.brandDeep)
                .disabled(nd.albums.isEmpty || running)
            }
            Note("Click an album to see its songs. Use the round button on a cover, or Add in the sidebar, to put it on the download list.")
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 16)], spacing: 18) {
                    ForEach(filteredAlbums, id: \.self) { al in
                        let id = al["id"].string
                        AlbumTile(album: al, rank: shelf == .frequent ? al["playCount"].int : nil, open: model.inspect == .navidromeAlbum(id), ticked: nd.albums.contains(id),
                                  downloaded: downloaded.contains(id), sent: sent.contains(id),
                                  select: { model.inspect = model.inspect == .navidromeAlbum(id) ? nil : .navidromeAlbum(id) },
                                  toggle: { nd.toggleAlbum(id) })
                    }
                }
                .padding(.vertical, 4)
                if shelf != .all && !shelfLoading && filteredAlbums.isEmpty {
                    ContentUnavailableView("Nothing here yet", systemImage: "music.note.list",
                                           description: Text(shelf == .starred ? "Star albums in Navidrome and they show up here." : shelf == .highest ? "Rate albums in Navidrome and they show up here." : "Play music from Navidrome and this list fills up."))
                }
            }
        }
        .task(id: shelf) { await loadShelf() }
    }

    private func loadShelf() async {
        guard shelf != .all else { return }
        let want = shelf
        shelfLoading = true
        defer { if want == shelf { shelfLoading = false } }
        do {
            let list = try await Core.shared.call("NavidromeAlbumList", JSON(want.kind), JSON(want == .random ? 60 : 200)).array
            guard want == shelf else { return }
            shelfAlbums = list
            error = nil
        } catch {
            guard want == shelf else { return }
            shelfAlbums = []
            self.error = error.localizedDescription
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
                Button(nd.playlists.isEmpty ? "Download" : "Download \(Fmt.plural(nd.playlists.count, "playlist"))") {
                    download(albums: [], playlists: Array(nd.playlists))
                }
                .buttonStyle(.borderedProminent).tint(.brandDeep)
                .disabled(nd.playlists.isEmpty || running)
            }
            Table(catalog["playlists"].array, selection: $chosenPlaylist) {
                TableColumn("") { (p: JSON) in
                    Toggle("", isOn: Binding(
                        get: { nd.playlists.contains(p["id"].string) },
                        set: { on in if on { nd.playlists.insert(p["id"].string) } else { nd.playlists.remove(p["id"].string) } }
                    )).labelsHidden().help("Put on the download list")
                }.width(28)
                TableColumn("Name") { (p: JSON) in Text(p["name"].string) }
                TableColumn("Songs") { (p: JSON) in Text(Fmt.count(p["songCount"].int)).monospacedDigit() }.width(70)
                TableColumn("Length") { (p: JSON) in Text(Fmt.duration(p["duration"].int)).monospacedDigit() }.width(80)
                TableColumn("Owner") { (p: JSON) in Text(p["owner"].string).foregroundStyle(.secondary) }.width(120)
            }
            .onChange(of: chosenPlaylist) { _, id in model.inspect = id.map { .navidromePlaylist($0) } }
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
    /// Plays, shown on the "Most played" list.
    var rank: Int? = nil
    /// Its details are in the right sidebar.
    let open: Bool
    /// On the download list.
    let ticked: Bool
    let downloaded: Bool
    var sent = false
    let select: () -> Void
    let toggle: () -> Void
    @ViewState private var cover = ""
    @ViewState private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RemoteImage(source: cover)
                    .frame(width: 150, height: 150).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(open ? Color.primary.opacity(0.7) : ticked ? Color.brand : .clear, lineWidth: 3))
                if downloaded {
                    Image(systemName: sent ? "ipod" : "arrow.down.circle.fill")
                        .font(.title3).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, sent ? Color.onPlayer : Color.black.opacity(0.55))
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .help(sent ? "Already on the player" : "Already downloaded")
                }
                if ticked || hover {
                    Button(action: toggle) {
                        Image(systemName: ticked ? "checkmark.circle.fill" : "plus.circle.fill")
                            .font(.title2).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, ticked ? Color.brandDeep : Color.black.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .help(ticked ? "Take off the download list" : "Add to the download list")
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .frame(width: 150, height: 150)
            Text(album["name"].string).font(.callout.weight(.medium)).lineLimit(1)
            Text(album["artist"].string + (album["year"].int > 0 ? " · \(album["year"].int)" : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text((rank.map { Fmt.plural($0, "play") + " · " } ?? "") + Fmt.plural(album["songCount"].int, "song") + (ticked ? " · to download" : sent ? " · on the player" : downloaded ? " · downloaded" : "")).font(.caption2).foregroundStyle(ticked ? Color.brandDeep : Color.secondary)
        }
        .frame(width: 150)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hover = $0 }
        .contextMenu {
            Button(ticked ? "Take off the download list" : "Add to the download list", action: toggle)
            Button("Show songs", action: select)
        }
        .task(id: album["coverArt"].string) {
            let art = album["coverArt"].string
            guard !art.isEmpty else { return }
            cover = (try? await Core.shared.call("NavidromeCoverURL", JSON(art), JSON(300)).string) ?? ""
        }
    }
}

/// The right sidebar for an album or playlist on the server: its songs, and
/// a button to put it on the download list.
struct NavidromeDetail: View {
    @Environment(AppModel.self) private var model
    let id: String
    let isAlbum: Bool
    @ViewState private var full: JSON = .null
    @ViewState private var error: String?
    @ViewState private var cover = ""

    var body: some View {
        let nd = model.navidrome
        let base = (isAlbum ? nd.album(id) : nd.playlist(id)) ?? full
        let picked = isAlbum ? nd.albums.contains(id) : nd.playlists.contains(id)
        let downloaded = isAlbum && nd.catalog["downloaded"].strings.contains(id)
        let sent = isAlbum && nd.catalog["sent"].strings.contains(id)
        let songs = full[isAlbum ? "song" : "entry"].array
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(isAlbum ? "Album on Navidrome" : "Playlist on Navidrome").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { model.inspect = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Close")
                }
                RemoteImage(source: cover)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(base["name"].string).font(.title3.weight(.semibold)).textSelection(.enabled)
                Text(isAlbum ? base["artist"].string + (base["year"].int > 0 ? " · \(base["year"].int)" : "") : "By " + base["owner"].string)
                    .foregroundStyle(.secondary)
                Text(Fmt.plural(base["songCount"].int, "song") + " · " + Fmt.duration(base["duration"].int)
                     + (sent ? " · on the player" : downloaded ? " · downloaded" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                if picked {
                    Button { isAlbum ? nd.toggleAlbum(id) : nd.togglePlaylist(id) } label: {
                        Label("On the download list", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }.controlSize(.large).help("Click to take it off")
                } else {
                    Button { isAlbum ? nd.toggleAlbum(id) : nd.togglePlaylist(id) } label: {
                        Label(downloaded ? "Download again" : "Add to the download list", systemImage: "plus").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(.brandDeep).controlSize(.large)
                }
                if downloaded { Note(sent ? "Every song is already on the player." : "Every song is already on this Mac; Send copies it to the player.") }
                Divider()
                if let error {
                    ErrorText(message: error)
                } else if full.isNull {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(isAlbum ? (song["track"].int > 0 ? "\(song["track"].int)" : "") : "\(i + 1)")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(song["title"].string).lineLimit(1)
                                if !isAlbum || song["artist"].string != base["artist"].string {
                                    Text(song["artist"].string).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(Fmt.duration(song["duration"].int)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .help(song["suffix"].string.uppercased() + " · " + Fmt.size(song["size"].int64))
                    }
                }
            }
            .padding(14)
        }
        .task(id: id) {
            full = .null
            error = nil
            cover = ""
            let art = base["coverArt"].string
            if !art.isEmpty, let u = try? await Core.shared.call("NavidromeCoverURL", JSON(art), JSON(600)).string {
                if Task.isCancelled { return }
                cover = u
            }
            do {
                let v = try await Core.shared.call(isAlbum ? "NavidromeAlbum" : "NavidromePlaylist", JSON(id))
                if Task.isCancelled { return }
                full = v
                if cover.isEmpty, !v["coverArt"].string.isEmpty,
                   let u = try? await Core.shared.call("NavidromeCoverURL", v["coverArt"], JSON(600)).string, !Task.isCancelled {
                    cover = u
                }
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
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
