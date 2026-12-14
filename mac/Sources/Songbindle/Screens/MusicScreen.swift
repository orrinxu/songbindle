import AppKit
import SwiftUI

/// Music: the music on this Mac, where a tick means "goes to the player",
/// plus the songs that are only on the player. "Show" narrows every view to
/// what is on the player or what is not.
struct MusicScreen: View {
    @Environment(AppModel.self) private var model

    enum Tab: String, CaseIterable { case albums = "Albums", artists = "Artists", songs = "Songs" }
    @ViewState private var tab: Tab = .albums
    @ViewState private var artistFilter: String?
    @ViewState private var show: Show = .all
    @ViewState private var player = PlayerSongs()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Music").font(.largeTitle.weight(.semibold))
                Spacer()
                Picker("Show", selection: $show) { ForEach(Show.allCases, id: \.self) { Text($0.rawValue) } }
                    .fixedSize().disabled(model.root.isEmpty)
                    .help("Everything, only what is on the player, or only what is not")
                Picker("", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).fixedSize()
            }
            PcGate {
                VStack(alignment: .leading, spacing: 8) {
                    if tab != .songs && show != .notOnPlayer && player.onlyThere(model.library).count > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "externaldrive").foregroundStyle(.secondary)
                            Text("\(Fmt.plural(player.onlyThere(model.library).count, "song")) on the player \(player.onlyThere(model.library).count == 1 ? "is" : "are") not on this Mac.").foregroundStyle(.secondary)
                            Button("Show them") { show = .onPlayer; tab = .songs }.buttonStyle(.link)
                        }.font(.callout)
                    }
                    switch tab {
                    case .albums: AlbumsView(artistFilter: $artistFilter, show: show)
                    case .artists: ArtistsView(show: show) { artist in artistFilter = artist; tab = .albums }
                    case .songs: SongsView(show: show, player: player)
                    }
                }
            }
        }
        .padding(24)
        .task(id: "\(model.root)|\(model.generation)") { await player.load(model, refresh: false) }
        .onChange(of: model.root) { _, r in if r.isEmpty { show = .all } }
    }
}

enum Show: String, CaseIterable { case all = "Everything", onPlayer = "On the player", notOnPlayer = "Not on the player" }

/// The songs on the player's chosen storage, read in the background.
@MainActor
@Observable
final class PlayerSongs {
    private(set) var rows: [PlayerTrack] = []
    private(set) var loading = false
    private(set) var error: String?
    @ObservationIgnored private var loadedFor = ""
    @ObservationIgnored private var rowsRoot = ""
    @ObservationIgnored private var onlyCache: (key: String, rows: [PlayerTrack])?

    func load(_ model: AppModel, refresh: Bool) async {
        let root = model.root
        let key = "\(root)|\(model.generation)"
        guard !root.isEmpty else { rows = []; loadedFor = ""; rowsRoot = ""; return }
        if !refresh, loadedFor == key { return }
        if rowsRoot != root { rows = []; onlyCache = nil; error = nil }
        loading = true
        defer { loading = false }
        do {
            let r: [PlayerTrack] = try await Core.shared.call([PlayerTrack].self, "PlayerLibrary", JSON(root), JSON(refresh))
            guard root == model.root else { return }
            rows = r
            rowsRoot = root
            onlyCache = nil
            loadedFor = key
            error = nil
            let first = !model.scanned.contains(root) || refresh
            model.scanned.insert(root)
            if first { await model.refreshPendingPlaylists() }
        } catch {
            guard root == model.root else { return }
            rows = []
            rowsRoot = root
            onlyCache = nil
            self.error = error.localizedDescription
        }
    }

    /// The path below the music folder ("MUSIC/A/B.mp3" → "a/b.mp3"), how the Mac's songs are matched.
    static func relKey(_ path: String) -> String {
        // Only songs in the MUSIC folder can be copies of songs on this Mac;
        // anything else (Language Study, files at the top) never matches.
        guard let i = path.firstIndex(of: "/"), path[..<i].lowercased() == "music" else { return "\u{1}" + path.lowercased() }
        return String(path[path.index(after: i)...]).lowercased()
    }

    /// Songs on the player that are not in the music folders on this Mac.
    func onlyThere(_ lib: Library) -> [PlayerTrack] {
        let key = "\(rows.count)|\(lib.tracks.count)|\(lib.key ?? "")"
        if let c = onlyCache, c.key == key { return c.rows }
        let mac = Set(lib.tracks.map(\.key))
        let out = rows.filter { !mac.contains(Self.relKey($0.path)) }
        onlyCache = (key, out)
        return out
    }

    /// Where each song of the Mac is on the player, by its key.
    func paths() -> [String: String] {
        var m: [String: String] = [:]
        for r in rows { m[Self.relKey(r.path)] = r.path }
        return m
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
                            Text("Checking your music folders for changes…").font(.caption).foregroundStyle(.secondary)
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
    let show: Show
    @ViewState private var query = ""

    private var shown: [PcAlbum] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        return model.library.albums.filter { a in
            (artistFilter == nil || a.artist.lowercased() == artistFilter) && terms.allSatisfy { a.search.contains($0) } && show.keeps(a.tracks)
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
            ScrollView {
                if list.isEmpty {
                    Text(model.library.albums.isEmpty ? "No music was found in your folders. Add one in Settings." : "Nothing matches “\(query)”.")
                        .foregroundStyle(.secondary).padding(.top, 40).frame(maxWidth: .infinity)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 18)], spacing: 20) {
                    ForEach(list) { a in
                        AlbumCard(album: a, open: model.inspect == .album(a.key)) {
                            model.inspect = model.inspect == .album(a.key) ? nil : .album(a.key)
                        }
                    }
                }.padding(.vertical, 4)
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
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(open ? Color.primary.opacity(0.7) : c.send > 0 ? Color.brand : .clear, lineWidth: 3))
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

struct AlbumSheet: View {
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
    let show: Show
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
        return order.compactMap { m[$0] }.filter { (q.isEmpty || $0.key.contains(q)) && show.keeps($0.rows) }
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

// MARK: - Songs

extension Show {
    /// Whether a group with these songs is shown: on the player means some are there, not on it means some are not.
    func keeps(_ rows: [PcTrack]) -> Bool {
        switch self {
        case .all: true
        case .onPlayer: rows.contains { $0.onPlayer }
        case .notOnPlayer: rows.contains { !$0.onPlayer }
        }
    }
}

/// One line of the Songs table: a song on this Mac (mac set), on the player
/// (playerPath set), or both.
struct SongRow: Identifiable, Hashable {
    let id: String
    let mac: PcTrack?
    let playerPath: String?
    let title: String, artist: String, album: String, genre: String, format: String
    let year: Int, trackNo: Int, size: Int64
    let sortArtist: String
    var onlyOnPlayer: Bool { mac == nil }
    var placeText: String { mac == nil ? "only on player" : playerPath != nil ? "yes" : "no" }

    init(_ t: PcTrack, playerPath: String?) {
        id = "pc|" + t.rel; mac = t; self.playerPath = t.onPlayer ? (playerPath ?? "MUSIC/" + t.rel) : nil
        title = t.shownTitle; artist = t.artist; album = t.shownAlbum; genre = t.genre; format = t.format
        year = t.year; trackNo = t.trackNo; size = t.size; sortArtist = t.shownArtist
    }
    init(_ p: PlayerTrack) {
        id = "pl|" + p.path; mac = nil; playerPath = p.path
        title = p.shownTitle; artist = p.artist; album = p.shownAlbum; genre = p.genre; format = p.format
        year = p.year; trackNo = p.trackNo; size = p.size; sortArtist = p.shownArtist
    }
}

private struct SongsView: View {
    @Environment(AppModel.self) private var model
    let show: Show
    let player: PlayerSongs
    @ViewState private var query = ""
    @ViewState private var sort = [KeyPathComparator(\SongRow.sortArtist), KeyPathComparator(\SongRow.year), KeyPathComparator(\SongRow.album), KeyPathComparator(\SongRow.trackNo)]
    @ViewState private var picked: Set<SongRow.ID> = []
    @ViewState private var deleting: JSON?
    @ViewState private var deletePaths: [String] = []

    private var rows: [SongRow] {
        let lib = model.library
        let where_ = player.paths()
        var all: [SongRow] = []
        do {
            for t in lib.tracks {
                if show == .onPlayer && !t.onPlayer { continue }
                if show == .notOnPlayer && t.onPlayer { continue }
                all.append(SongRow(t, playerPath: where_[t.key]))
            }
        }
        if show != .notOnPlayer {
            all += player.onlyThere(lib).map(SongRow.init)
        }
        let terms = query.lowercased().split(separator: " ").map(String.init)
        if !terms.isEmpty {
            all = all.filter { r in
                let s = [r.title, r.artist, r.sortArtist, r.album, String(r.year), r.genre, r.format, r.mac?.rel ?? r.playerPath ?? ""].joined(separator: "\u{1}").lowercased()
                return terms.allSatisfy { s.contains($0) }
            }
        }
        return all.sorted(using: sort)
    }

    var body: some View {
        let lib = model.library
        let list = rows
        let chosen = list.filter { picked.contains($0.id) }
        let onPlayer = chosen.compactMap(\.playerPath)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TickBar(query: $query, prompt: "Search every column", shown: list.compactMap(\.mac))
                if player.loading { ProgressView().controlSize(.small).help("Reading the player") }
                Button("Read again") {
                    Task { await lib.load(root: model.root, rescan: true); await player.load(model, refresh: true) }
                }
                .help("Look in your music folders and on the player for new files")
            }
            if lib.problems > 0 {
                Note("\(Fmt.plural(lib.problems, "file")) \(lib.problems == 1 ? "has" : "have") no readable tags and \(lib.problems == 1 ? "is" : "are") listed by file name.")
            }
            if let e = player.error { ErrorText(message: "The player could not be read: " + e) }
            if !onPlayer.isEmpty {
                HStack {
                    Text("\(Fmt.plural(chosen.count, "song")) selected, \(onPlayer.count) on the player").foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy to Language Study") { study(onPlayer) }
                        .help("Copy them into the player’s Language Study folder")
                    Button("Delete \(onPlayer.count) from the player…") { askDelete(onPlayer) }
                }.font(.callout)
            }
            HStack(spacing: 12) {
                Table(list, selection: $picked, sortOrder: $sort) {
                    TableColumn("") { (r: SongRow) in
                        if let t = r.mac {
                            Toggle("", isOn: Binding(get: { lib.isTicked(t) }, set: { lib.set([t], on: $0) })).labelsHidden()
                                .help("Tick to send it to the player")
                        } else {
                            Image(systemName: "externaldrive").foregroundStyle(.secondary).help("Only on the player, not on this Mac")
                        }
                    }.width(24)
                    TableColumn("Title", value: \.title) { r in
                        HStack(spacing: 6) {
                            if r.playerPath != nil {
                                Button { play(r, in: list) } label: { Image(systemName: "play.fill").font(.caption) }
                                    .buttonStyle(.borderless).help("Play from the player")
                            }
                            Text(r.title).foregroundStyle(r.onlyOnPlayer ? .secondary : .primary)
                        }
                    }
                    TableColumn("Artist", value: \.artist)
                    TableColumn("Album", value: \.album)
                    TableColumn("Year", value: \.year) { r in Text(r.year > 0 ? String(r.year) : "").monospacedDigit() }.width(50)
                    TableColumn("#", value: \.trackNo) { r in Text(r.trackNo > 0 ? String(r.trackNo) : "").monospacedDigit() }.width(32)
                    TableColumn("Genre", value: \.genre).width(min: 60, ideal: 90)
                    TableColumn("Format", value: \.format) { r in Text(r.format.uppercased()) }.width(56)
                    TableColumn("Size", value: \.size) { r in Text(Fmt.size(r.size)).monospacedDigit() }.width(70)
                    TableColumn("On player", value: \.placeText) { r in
                        Text(r.placeText).foregroundStyle(r.playerPath != nil ? Color.brandDeep : Color.secondary)
                    }.width(90)
                }
                .contextMenu(forSelectionType: SongRow.ID.self) { ids in
                    let sel = list.filter { ids.contains($0.id) }
                    let paths = sel.compactMap(\.playerPath)
                    let mac = sel.compactMap(\.mac)
                    if !mac.isEmpty {
                        Button("Tick to send") { lib.set(mac, on: true) }
                        Button("Untick") { lib.set(mac, on: false) }
                    }
                    if !paths.isEmpty {
                        Divider()
                        Button("Copy to Language Study") { study(paths) }
                        Button("Delete \(paths.count == 1 ? "it" : "\(paths.count)") from the player…") { askDelete(paths) }
                    }
                }
            }
            if show == .onPlayer && player.rows.isEmpty && !player.loading && player.error == nil {
                Note("Nothing was found on the player.")
            }
        }
        .onChange(of: picked) { _, ids in
            if ids.count == 1, let id = ids.first {
                model.inspect = id.hasPrefix("pc|") ? .macTrack(String(id.dropFirst(3))) : .playerTrack(String(id.dropFirst(3)))
            } else if case .macTrack = model.inspect { model.inspect = nil }
            else if case .playerTrack = model.inspect { model.inspect = nil }
        }
        .sheet(item: $deleting) { pv in
            DeleteSheet(preview: pv, root: model.root, paths: deletePaths) { done in
                deleting = nil
                if done {
                    picked = []
                    model.library.drop()
                    Task {
                        await model.refreshStorages()
                        model.changed()
                        await model.refreshPendingPlaylists()
                    }
                }
            }
        }
    }

    private func play(_ r: SongRow, in list: [SongRow]) {
        let playable = list.filter { $0.playerPath != nil }
        let items = playable.map { Preview.Item(root: model.root, path: $0.playerPath!, title: $0.title, artist: $0.artist) }
        Preview.shared.play(items, at: playable.firstIndex(of: r) ?? 0)
    }

    private func study(_ paths: [String]) {
        run(model) {
            model.studyPlan = try await Core.shared.call("StudyPlan", JSON(model.root), JSON(paths))
            model.screen = .changes
        }
    }

    private func askDelete(_ paths: [String]) {
        deletePaths = paths
        run(model) { deleting = try await Core.shared.call("DeletePreview", JSON(model.root), JSON(paths)) }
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
            do {
                let v = try await load()
                if Task.isCancelled { return } // another song was chosen meanwhile
                info = v
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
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
                    Note("Playlists that still list deleted tracks (not changed here; Songbindle’s own playlists are rebuilt the next time you send, others are left as they are): " + r["playlists"].strings.joined(separator: ", ") + ".")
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
                    Button(error == nil ? "Cancel" : "Close") { finish(error != nil) }.keyboardShortcut(.cancelAction).disabled(busy)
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
