import AppKit
import SwiftUI

/// Music: the music on this Mac (Albums, Artists, Songs), where a tick means
/// "goes to the player", and what is on the player now (On the player), where
/// a tick means "delete from the player" or "send to Language Study".
struct MusicScreen: View {
    @Environment(AppModel.self) private var model

    enum Tab: String, CaseIterable { case albums = "Albums", artists = "Artists", songs = "Songs", onPlayer = "On the player" }
    @ViewState private var tab: Tab = .albums
    @ViewState private var artistFilter: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Music").font(.largeTitle.weight(.semibold))
                Spacer()
                Picker("", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).fixedSize()
            }
            if tab == .onPlayer {
                PlayerFilesView()
            } else {
                PcGate {
                    switch tab {
                    case .albums: AlbumsView(artistFilter: $artistFilter)
                    case .artists: ArtistsView { artist in artistFilter = artist; tab = .albums }
                    default: SongsView()
                    }
                }
            }
        }
        .padding(24)
    }
}

// MARK: - The gate: no folders, reading, errors

/// Shows "where is your music", "reading…" or an error, and the content once the library is read.
private struct PcGate<Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var content: () -> Content

    var body: some View {
        let lib = model.library
        Group {
            if model.settings["libraryFolders"].array.isEmpty {
                ContentUnavailableView {
                    Label("Where is your music?", systemImage: "folder.badge.questionmark")
                } description: {
                    Text("Choose the folder on this Mac that holds your music. Songbindle only reads it. Navidrome downloads get their own folder automatically.")
                } actions: {
                    Button("Choose music folder…") {
                        run(model) {
                            model.settings = try await Core.shared.call("AddLibraryFolder")
                            lib.drop()
                            model.changed()
                        }
                    }.buttonStyle(.borderedProminent).tint(.brandDeep)
                }
            } else if let e = lib.error, !lib.isLoaded {
                VStack(alignment: .leading, spacing: 10) {
                    ErrorText(message: e)
                    HStack {
                        Button("Open Settings") { model.screen = .settings }
                        Button("Try again") { Task { await lib.load(root: model.root, rescan: true) } }
                    }
                    Spacer()
                }
            } else if !lib.isLoaded || lib.key != model.root {
                ProgressView("Reading the tags of your music. A big library takes a minute the first time.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if lib.refreshing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Showing your music from last time while checking for changes…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if lib.seeded { Note("First run: the songs already on the player are ticked, so nothing changes there until you change a tick. New music starts unticked.") }
                    if lib.noSelection { Note("No player is connected, so there is no selection to start from. The first change you make saves one.") }
                    content()
                }
            }
        }
        .task(id: "\(model.root)|\(model.generation)|\(model.settings["libraryFolders"])") {
            await lib.load(root: model.root)
        }
    }
}

/// Search, Select all / Deselect all (on what is shown), the tick count and the save state.
private struct TickBar: View {
    @Environment(AppModel.self) private var model
    @Binding var query: String
    let prompt: String
    let shown: [PcTrack]

    var body: some View {
        let lib = model.library
        let c = lib.count(shown)
        let total = shown.count == lib.tracks.count ? c : lib.count(lib.tracks)
        HStack {
            TextField(prompt, text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
            Button("Select all") { lib.set(shown, on: true) }.disabled(c.on == c.n)
            Button("Deselect all") { lib.set(shown, on: false) }.disabled(c.on == 0)
            Text("\(Fmt.count(total.on)) of \(Fmt.plural(total.n, "song")) ticked" + (shown.count == lib.tracks.count ? "" : ", \(Fmt.count(shown.count)) shown"))
                .foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Text(lib.saveText).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The round + / tick button on a cover.
private struct TickButton: View {
    @Environment(AppModel.self) private var model
    let rows: [PcTrack]
    let name: String
    var body: some View {
        let c = model.library.count(rows)
        let symbol = c.on == 0 ? "plus.circle.fill" : c.on < c.n ? "minus.circle.fill" : "checkmark.circle.fill"
        let tint: Color = c.send > 0 ? .brandDeep : c.on > 0 ? .brand : .gray
        Button { model.library.toggle(rows) } label: {
            Image(systemName: symbol).font(.system(size: 26)).symbolRenderingMode(.palette).foregroundStyle(.white, tint)
                .shadow(radius: 2)
        }
        .buttonStyle(.plain)
        .help(c.on < c.n ? "Add \(name) to the bundle" : "Take \(name) out of the bundle")
    }
}

/// A PC cover, loaded from the first track of the group.
private struct PcCover: View {
    let rel: String
    var body: some View {
        CoverView(key: "pc|" + rel) { try await Core.shared.call("PcCover", JSON(rel)) }
    }
}

// MARK: - Albums

private struct AlbumsView: View {
    @Environment(AppModel.self) private var model
    @Binding var artistFilter: String?
    @ViewState private var query = ""
    @ViewState private var open: String?

    private var shown: [PcAlbum] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        return model.library.albums.filter { a in
            (artistFilter == nil || a.artist.lowercased() == artistFilter) && terms.allSatisfy { a.search.contains($0) }
        }
    }

    var body: some View {
        let list = shown
        VStack(alignment: .leading, spacing: 10) {
            TickBar(query: $query, prompt: "Artist, album or song", shown: list.flatMap(\.tracks))
            if let artistFilter {
                HStack {
                    Button("Show every artist") { self.artistFilter = nil }
                    Text(list.first?.artist ?? artistFilter).bold()
                }
            }
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    if list.isEmpty {
                        Text(model.library.albums.isEmpty ? "No music was found in your folders. Add one in Settings." : "Nothing matches “\(query)”.")
                            .foregroundStyle(.secondary).padding(.top, 40).frame(maxWidth: .infinity)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 18)], spacing: 20) {
                        ForEach(list) { a in
                            AlbumCard(album: a, open: open == a.key) { open = open == a.key ? nil : a.key }
                        }
                    }.padding(.vertical, 4)
                }
                if let key = open, let a = model.library.albums.first(where: { $0.key == key }) {
                    AlbumSheet(album: a) { open = nil }
                        .frame(width: 340)
                }
            }
        }
    }
}

private struct AlbumCard: View {
    @Environment(AppModel.self) private var model
    let album: PcAlbum
    let open: Bool
    let tap: () -> Void

    var body: some View {
        let c = model.library.count(album.tracks)
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                Button(action: tap) {
                    PcCover(rel: album.tracks[0].rel)
                        .frame(width: 160, height: 160).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(open ? Color.accentColor : c.send > 0 ? Color.brand : .clear, lineWidth: 3))
                }.buttonStyle(.plain)
                TickButton(rows: album.tracks, name: album.name).padding(6)
            }
            Text(album.name).font(.callout.weight(.medium)).lineLimit(1)
            Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(c.stateText).font(.caption2).foregroundStyle(c.send > 0 ? Color.brandDeep : Color.secondary)
        }
        .frame(width: 160)
        .help(album.name + ", " + album.artist)
    }
}

private struct AlbumSheet: View {
    @Environment(AppModel.self) private var model
    let album: PcAlbum
    let close: () -> Void

    var body: some View {
        let lib = model.library
        let c = lib.count(album.tracks)
        let formats = Array(Set(album.tracks.map { $0.format.uppercased() }.filter { !$0.isEmpty })).sorted().joined(separator: ", ")
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.name).font(.title3.weight(.semibold))
                    Text([album.artist, album.year > 0 ? String(album.year) : "", formats].filter { !$0.isEmpty }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { close() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
            Button(c.on < c.n ? "Add album to bundle" : c.send > 0 ? "Take out of bundle" : "Untick album") { lib.toggle(album.tracks) }
            List(album.tracks) { t in
                Toggle(isOn: Binding(get: { lib.isTicked(t) }, set: { lib.set([t], on: $0) })) {
                    HStack {
                        Text(t.trackNo > 0 ? String(t.trackNo) : "").monospacedDigit().foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                        Text(t.shownTitle).lineLimit(1)
                        Spacer()
                        if t.onPlayer { Text("On the player").font(.caption2).foregroundStyle(Color.brandDeep) }
                    }
                }
                .help(t.rel)
            }
            .listStyle(.inset)
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Artists

private struct ArtistsView: View {
    @Environment(AppModel.self) private var model
    let openArtist: (String) -> Void
    @ViewState private var query = ""

    struct Group: Identifiable {
        let key: String
        let name: String
        var albums: [PcAlbum]
        var rows: [PcTrack]
        var id: String { key }
    }

    private var groups: [Group] {
        var m: [String: Group] = [:]
        var order: [String] = []
        for a in model.library.albums {
            let k = a.artist.lowercased()
            if m[k] == nil { m[k] = Group(key: k, name: a.artist, albums: [], rows: []); order.append(k) }
            m[k]!.albums.append(a)
            m[k]!.rows.append(contentsOf: a.tracks)
        }
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        return order.compactMap { m[$0] }.filter { q.isEmpty || $0.key.contains(q) }
    }

    var body: some View {
        let list = groups
        VStack(alignment: .leading, spacing: 10) {
            TickBar(query: $query, prompt: "Artist", shown: list.flatMap(\.rows))
            ScrollView {
                if list.isEmpty { Text("No artist matches.").foregroundStyle(.secondary).padding(.top, 40) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 18)], spacing: 20) {
                    ForEach(list) { g in
                        let c = model.library.count(g.rows)
                        VStack(alignment: .leading, spacing: 4) {
                            ZStack(alignment: .bottomTrailing) {
                                Button { openArtist(g.key) } label: {
                                    PcCover(rel: g.albums[0].tracks[0].rel)
                                        .frame(width: 160, height: 160).clipped().clipShape(Circle())
                                }.buttonStyle(.plain)
                                TickButton(rows: g.rows, name: g.name).padding(6)
                            }
                            Text(g.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text("\(Fmt.plural(g.albums.count, "album")), \(Fmt.plural(g.rows.count, "song"))").font(.caption).foregroundStyle(.secondary)
                            Text(c.stateText).font(.caption2).foregroundStyle(c.send > 0 ? Color.brandDeep : Color.secondary)
                        }.frame(width: 160)
                    }
                }.padding(.vertical, 4)
            }
        }
    }
}

// MARK: - Songs (on this Mac)

private struct SongsView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var query = ""
    @ViewState private var sort = [KeyPathComparator(\PcTrack.shownArtist), KeyPathComparator(\PcTrack.year), KeyPathComparator(\PcTrack.shownAlbum), KeyPathComparator(\PcTrack.discNo), KeyPathComparator(\PcTrack.trackNo)]
    @ViewState private var focus: PcTrack.ID?

    private var rows: [PcTrack] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        let base = terms.isEmpty ? model.library.tracks : model.library.tracks.filter { t in
            let s = [t.title, t.artist, t.albumArtist, t.album, String(t.year), t.genre, t.format, t.rel].joined(separator: "\u{1}").lowercased()
            return terms.allSatisfy { s.contains($0) }
        }
        return base.sorted(using: sort)
    }

    var body: some View {
        let lib = model.library
        let list = rows
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TickBar(query: $query, prompt: "Search every column", shown: list)
                Button("Read again") { Task { await lib.load(root: model.root, rescan: true) } }
                    .help("Look in your music folders for new files")
            }
            if lib.problems > 0 {
                Note("\(Fmt.plural(lib.problems, "file")) \(lib.problems == 1 ? "has" : "have") no readable tags and \(lib.problems == 1 ? "is" : "are") listed by file name.")
            }
            HStack(spacing: 12) {
                Table(list, selection: $focus, sortOrder: $sort) {
                    TableColumn("") { (t: PcTrack) in
                        Toggle("", isOn: Binding(get: { lib.isTicked(t) }, set: { lib.set([t], on: $0) })).labelsHidden()
                    }.width(24)
                    TableColumn("Title", value: \.shownTitle)
                    TableColumn("Artist", value: \.artist)
                    TableColumn("Album", value: \.shownAlbum)
                    TableColumn("Year", value: \.year) { t in Text(t.year > 0 ? String(t.year) : "").monospacedDigit() }.width(50)
                    TableColumn("#", value: \.trackNo) { t in Text(t.trackNo > 0 ? String(t.trackNo) : "").monospacedDigit() }.width(32)
                    TableColumn("Genre", value: \.genre).width(min: 60, ideal: 90)
                    TableColumn("Format", value: \.format) { t in Text(t.format.uppercased()) }.width(56)
                    TableColumn("Size", value: \.size) { t in Text(Fmt.size(t.size)).monospacedDigit() }.width(70)
                    TableColumn("On player") { (t: PcTrack) in
                        Text(t.onPlayer ? "yes" : "no").foregroundStyle(t.onPlayer ? Color.brandDeep : Color.secondary)
                    }.width(64)
                }
                if let id = focus {
                    TrackInfoPanel(key: "pc|" + id) { try await Core.shared.call("PcTrackInfo", JSON(id)) } close: { focus = nil }
                        .frame(width: 280)
                }
            }
        }
    }
}

/// The picture and tags of one file (PcTrackInfo / PlayerTrackInfo).
struct TrackInfoPanel: View {
    let key: String
    let load: () async throws -> JSON
    let close: () -> Void
    @ViewState private var info: JSON = .null
    @ViewState private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Spacer()
                    Button { close() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
                ErrorText(message: error)
                if info.isNull && error == nil { ProgressView("Reading the file").frame(maxWidth: .infinity) }
                if !info.isNull {
                    RemoteImage(source: info["art"].string)
                        .frame(width: 250, height: 250).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                    if !info["art"].string.isEmpty { Text("Picture: " + info["artSource"].string).font(.caption).foregroundStyle(.secondary) }
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                        row("Title", info["title"].string)
                        row("Artist", info["artist"].string)
                        row("Album artist", info["albumArtist"].string)
                        row("Album", info["album"].string)
                        row("Year", info["year"].int > 0 ? String(info["year"].int) : "")
                        row("Track", info["trackNo"].int > 0 ? String(info["trackNo"].int) : "")
                        row("Disc", info["discNo"].int > 0 ? String(info["discNo"].int) : "")
                        row("Genre", info["genre"].string)
                        row("Format", info["format"].string.uppercased())
                        row("Size", Fmt.size(info["size"].int64))
                        row("Path", info["path"].string)
                    }.font(.callout)
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(info["path"].string, inFileViewerRootedAtPath: "") }
                }
            }.padding(12)
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .task(id: key) {
            info = .null
            error = nil
            do { info = try await load() } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func row(_ k: String, _ v: String) -> some View {
        if !v.isEmpty {
            GridRow {
                Text(k).foregroundStyle(.secondary)
                Text(v).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - On the player

/// One audio file on the player (the engine's PlayerRow).
struct PlayerTrack: Decodable, Identifiable, Hashable {
    let path: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let genre: String
    let year: Int
    let trackNo: Int
    let discNo: Int
    let format: String
    let size: Int64
    let ours: Bool
    var id: String { path }
    var shownTitle: String { title.isEmpty ? (path as NSString).lastPathComponent : title }
    var shownAlbum: String { album.isEmpty ? "(unknown album)" : album }
    var shownArtist: String { !albumArtist.isEmpty ? albumArtist : !artist.isEmpty ? artist : "(unknown artist)" }
    var oursText: String { ours ? "yes" : "other" }
}

private struct PlayerFilesView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var rows: [PlayerTrack] = []
    @ViewState private var loadedFor = ""
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var ticked: Set<String> = []
    @ViewState private var query = ""
    @ViewState private var sort = [KeyPathComparator(\PlayerTrack.shownArtist), KeyPathComparator(\PlayerTrack.year), KeyPathComparator(\PlayerTrack.shownAlbum), KeyPathComparator(\PlayerTrack.discNo), KeyPathComparator(\PlayerTrack.trackNo)]
    @ViewState private var focus: PlayerTrack.ID?
    @ViewState private var deleting: JSON?

    private var shown: [PlayerTrack] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        let base = terms.isEmpty ? rows : rows.filter { t in
            let s = [t.title, t.artist, t.albumArtist, t.album, String(t.year), t.genre, t.format, t.path].joined(separator: "\u{1}").lowercased()
            return terms.allSatisfy { s.contains($0) }
        }
        return base.sorted(using: sort)
    }

    var body: some View {
        Group {
            if model.root.isEmpty {
                NoStorageView()
            } else if let error {
                VStack(alignment: .leading) {
                    ErrorText(message: error)
                    Button("Try again") { Task { await load(refresh: true) } }
                    Spacer()
                }
            } else if loading && rows.isEmpty {
                ProgressView("Reading the player. A big library takes a minute the first time.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .task(id: "\(model.root)|\(model.generation)") { await load(refresh: false) }
        .sheet(item: $deleting) { pv in
            DeleteSheet(preview: pv, root: model.root, paths: rows.filter { ticked.contains($0.path) }.map(\.path)) { done in
                deleting = nil
                if done {
                    ticked = []
                    model.library.drop()
                    Task {
                        await model.refreshStorages()
                        await load(refresh: false)
                        await model.refreshPendingPlaylists()
                    }
                }
            }
        }
    }

    private var content: some View {
        let list = shown
        let n = rows.filter { ticked.contains($0.path) }
        let bytes = n.reduce(Int64(0)) { $0 + $1.size }
        return VStack(alignment: .leading, spacing: 8) {
            Note("Every audio file Songbindle finds on this storage, including music that was already there. Tick some to delete them or to copy them to the player’s Language Study folder; deleting lists them first and asks.")
            HStack {
                TextField("Search every column", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Button("Select all") { list.forEach { ticked.insert($0.path) } }
                Button("Deselect all") { list.forEach { ticked.remove($0.path) } }
                Text("\(Fmt.count(n.count)) of \(Fmt.count(rows.count)) ticked, \(Fmt.size(bytes))" + (list.count == rows.count ? "" : ", \(Fmt.count(list.count)) shown"))
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Read again") { Task { await load(refresh: true) } }
                Button("Language Study") {
                    run(model) {
                        let p = try await Core.shared.call("StudyPlan", JSON(model.root), JSON(n.map(\.path)))
                        model.studyPlan = p
                        model.screen = .changes
                    }
                }
                .disabled(n.isEmpty)
                .help("Copy the ticked songs to the player’s Language Study folder")
                Button(n.isEmpty ? "Delete from player…" : "Delete \(Fmt.count(n.count)) from player…") {
                    run(model) { deleting = try await Core.shared.call("DeletePreview", JSON(model.root), JSON(n.map(\.path))) }
                }
                .disabled(n.isEmpty)
            }
            HStack(spacing: 12) {
                Table(list, selection: $focus, sortOrder: $sort) {
                    TableColumn("") { (t: PlayerTrack) in
                        Toggle("", isOn: Binding(get: { ticked.contains(t.path) }, set: { on in if on { ticked.insert(t.path) } else { ticked.remove(t.path) } }))
                            .labelsHidden()
                    }.width(24)
                    TableColumn("Title", value: \.shownTitle) { t in
                        HStack(spacing: 6) {
                            Button {
                                let items = list.map { Preview.Item(root: model.root, path: $0.path, title: $0.shownTitle, artist: $0.artist) }
                                Preview.shared.play(items, at: list.firstIndex(of: t) ?? 0)
                            } label: { Image(systemName: "play.fill").font(.caption) }
                            .buttonStyle(.borderless).help("Play")
                            Text(t.shownTitle)
                        }
                    }
                    TableColumn("Artist", value: \.artist)
                    TableColumn("Album", value: \.shownAlbum)
                    TableColumn("Year", value: \.year) { t in Text(t.year > 0 ? String(t.year) : "").monospacedDigit() }.width(50)
                    TableColumn("#", value: \.trackNo) { t in Text(t.trackNo > 0 ? String(t.trackNo) : "").monospacedDigit() }.width(32)
                    TableColumn("Genre", value: \.genre).width(min: 60, ideal: 90)
                    TableColumn("Format", value: \.format) { t in Text(t.format.uppercased()) }.width(56)
                    TableColumn("Size", value: \.size) { t in Text(Fmt.size(t.size)).monospacedDigit() }.width(70)
                    TableColumn("Songbindle", value: \.oursText) { t in
                        Text(t.oursText).foregroundStyle(t.ours ? Color.brandDeep : Color.secondary)
                    }.width(76)
                }
                if let id = focus {
                    TrackInfoPanel(key: model.root + "|" + id) { try await Core.shared.call("PlayerTrackInfo", JSON(model.root), JSON(id)) } close: { focus = nil }
                        .frame(width: 280)
                }
            }
        }
    }

    private func load(refresh: Bool) async {
        let root = model.root
        guard !root.isEmpty else { return }
        if !refresh, loadedFor == "\(root)|\(model.generation)" { return }
        loading = true
        defer { loading = false }
        do {
            let r: [PlayerTrack] = try await Core.shared.call([PlayerTrack].self, "PlayerLibrary", JSON(root), JSON(refresh))
            guard root == model.root else { return }
            rows = r
            ticked = ticked.intersection(Set(r.map(\.path)))
            loadedFor = "\(root)|\(model.generation)"
            error = nil
            let first = !model.scanned.contains(root) || refresh
            model.scanned.insert(root)
            if first { await model.refreshPendingPlaylists() }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// "Delete from the player?" with exactly what goes, then what happened.
private struct DeleteSheet: View {
    let preview: JSON
    let root: String
    let paths: [String]
    let finish: (Bool) -> Void
    @ViewState private var busy = false
    @ViewState private var result: JSON?
    @ViewState private var error: String?

    var body: some View {
        let files = preview["files"].array
        VStack(alignment: .leading, spacing: 12) {
            Text(result == nil ? "Delete from the player?" : "Deleted").font(.title2.weight(.semibold))
            if let r = result {
                Text("\(Fmt.count(r["deleted"].array.count)) deleted (\(Fmt.size(r["bytes"].int64)))"
                    + (r["removedFolders"].int > 0 ? ", \(Fmt.plural(r["removedFolders"].int, "empty folder")) removed" : "")
                    + (r["unticked"].int > 0 ? ", \(r["unticked"].int) unticked in the selection" : "") + ".")
                if !r["failed"].array.isEmpty {
                    ErrorText(message: "\(r["failed"].array.count) failed: " + r["failed"].strings.prefix(10).joined(separator: "; "))
                }
                if !r["playlists"].array.isEmpty {
                    Note("Playlists that still list deleted tracks (not changed; they are rebuilt the next time you send): " + r["playlists"].strings.joined(separator: ", ") + ".")
                }
            } else {
                Text("\(Fmt.plural(files.count, "file")), \(Fmt.size(preview["bytes"].int64)) will be deleted from \(root). This cannot be undone.")
                if preview["foreign"].int > 0 {
                    Label("\(preview["foreign"].int) of them were not copied by Songbindle (music that was already on the player or copied by hand). They are deleted too.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.warn)
                }
                List(files, id: \.self) { f in
                    HStack {
                        Text(f["path"].string).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !f["ours"].bool { Text("other").font(.caption).foregroundStyle(.secondary) }
                        Text(Fmt.size(f["size"].int64)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }.frame(height: 220)
                if preview["untick"].int > 0 {
                    Note("\(preview["untick"].int) of them are ticked in Music. They will be unticked so the next send does not put them back.")
                }
                if !preview["playlists"].array.isEmpty {
                    Note("These playlists list some of the files and will have missing entries (they are not changed): " + preview["playlists"].strings.joined(separator: ", ") + ".")
                }
                Note("Folders left empty inside the music folder are removed too. The files on this Mac are never touched.")
                ErrorText(message: error)
            }
            HStack {
                Spacer()
                if result == nil {
                    Button("Cancel") { finish(false) }.keyboardShortcut(.cancelAction).disabled(busy)
                    Button(busy ? "Deleting…" : "Delete \(Fmt.plural(files.count, "file")) (\(Fmt.size(preview["bytes"].int64)))") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do { result = try await Core.shared.call("DeleteFromPlayer", JSON(root), JSON(paths)) } catch { self.error = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.borderedProminent).tint(.warn).disabled(busy)
                } else {
                    Button("Close") { finish(true) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
