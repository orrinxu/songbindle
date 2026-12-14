import SwiftUI

/// The bundle: the panel on the right that is always there. It shows the
/// storage, the room on it, what is ticked to go, and one Send button. Send
/// copies the songs, then writes the playlists, through the same plans the
/// "What will change" screen shows. It never removes anything by itself: a
/// plan that removes files, or that does not fit, opens the review instead.
struct BundlePanel: View {
    @Environment(AppModel.self) private var model
    @ViewState private var running: Run?
    @ViewState private var done: String?
    @ViewState private var error: String?

    struct Run: Equatable {
        var text: String
        var fraction: Double = 0
        var detail = ""
        var copying = false
        var stopping = false
    }

    private var options: (art: Bool, remove: Bool, embed: Bool) {
        let s = model.settings
        return (s["syncArt"].isNull ? true : s["syncArt"].bool, s["syncRemove"].bool, s["embedArt"].isNull ? true : s["embedArt"].bool)
    }

    var body: some View {
        let c = model.current
        let snap = c.map(snapshot)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let c, let snap { connected(c, snap) } else { notConnected }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let snap { actions(snap) } else { notConnectedActions }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .task { await resume() }
        .task(id: "\(model.root)|\(model.generation)") {
            if !model.settings["libraryFolders"].array.isEmpty { await model.library.load(root: model.root) }
            if model.pendingFor != model.root { await model.refreshPendingPlaylists() }
        }
    }

    // MARK: No player

    private var notConnected: some View {
        let lib = model.library
        let n = lib.isLoaded ? lib.count(lib.tracks) : nil
        return VStack(alignment: .leading, spacing: 12) {
            Text(model.ready ? "No player yet" : "Looking for your player").font(.title2.weight(.semibold))
            Image(systemName: "cable.connector").font(.system(size: 54)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 10)
            if let n, n.on > 0 {
                Text("\(Fmt.plural(n.on, "song")) ticked. What is already on the player is skipped.")
            }
            Text("Connect the player with USB and let it open as a drive. You can fill the bundle before that.").foregroundStyle(.secondary)
            ErrorText(message: error)
        }
    }

    @ViewBuilder private var notConnectedActions: some View {
        Button { Task { await lookAgain() } } label: { Text("Look again").frame(maxWidth: .infinity) }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(.brandDeep)
        Button("Pick its folder by hand") {
            run(model) {
                let s = try await Core.shared.call("PickFolder")
                if !s.isNull { model.root = s["root"].string }
                await model.refreshStorages()
            }
        }.buttonStyle(.link)
    }

    private func lookAgain() async {
        error = nil
        await model.refreshStorages()
        if model.current == nil { error = "Still no drive with a MUSIC folder." }
    }

    // MARK: Connected

    /// What the panel shows for the chosen storage, worked out once per draw.
    struct Snapshot {
        var ready = false
        var cnt = TickCount()
        var going: [(PcAlbum, TickCount)] = []
        var unticked = 0
        var pls: [JSON] = []
        var hasLib = false
        var total: Int64 = 0
        var free: Int64 = 0
        var left: Int64 { free - cnt.bytes }
    }

    private func snapshot(_ c: JSON) -> Snapshot {
        let lib = model.library
        var s = Snapshot()
        s.ready = lib.isLoaded && lib.key == model.root
        s.cnt = s.ready ? lib.count(lib.tracks) : TickCount()
        s.going = s.ready ? lib.albums.map { ($0, lib.count($0.tracks)) }.filter { $0.1.send > 0 } : []
        s.unticked = s.ready ? s.cnt.have - (s.cnt.on - s.cnt.send) : 0
        s.pls = model.pendingFor == model.root ? model.pendingPlaylists : []
        s.hasLib = !model.settings["libraryFolders"].array.isEmpty
        s.total = c["totalBytes"].int64
        s.free = c["freeBytes"].int64
        return s
    }

    @ViewBuilder private func connected(_ c: JSON, _ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(c["model"]["known"].bool ? c["model"]["name"].string.replacingOccurrences(of: "Sony ", with: "") : "Your player")
                .font(.title2.weight(.semibold))
            if model.storages.count > 1 {
                Picker("", selection: Binding(get: { model.root }, set: { model.root = $0 })) {
                    ForEach(model.storages, id: \.self) { st in Text(AppModel.storageName(st)).tag(st["root"].string) }
                }
                .pickerStyle(.segmented).labelsHidden().disabled(running != nil)
            } else {
                Text(AppModel.storageName(c) + ", connected").foregroundStyle(.secondary)
            }
        }

        CoverStack(albums: s.going.map(\.0), hasPlaylists: !s.pls.isEmpty)

        if s.total > 0 {
            Gauge(used: s.total - s.free, adding: min(s.cnt.bytes, max(0, s.free)), total: s.total)
            if s.left < 0 {
                Text("\(Fmt.size(-s.left)) too much. ").bold().foregroundStyle(Color.warn) + Text("Take something out of the bundle.").foregroundStyle(Color.warn)
            } else {
                Text(Fmt.bytes(s.left) + " free").bold() + Text(" of " + Fmt.bytes(s.total) + (s.cnt.bytes > 0 ? " once this is sent" : "")).foregroundStyle(.secondary)
            }
        }

        if let r = running {
            VStack(alignment: .leading, spacing: 6) {
                Text(r.text).bold()
                ProgressView(value: r.fraction)
                Text(r.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(s.going.prefix(5), id: \.0.key) { a, n in
                    HStack(spacing: 10) {
                        CoverView(key: "pc|" + a.tracks[0].rel) { try await Core.shared.call("PcCover", JSON(a.tracks[0].rel)) }
                            .frame(width: 38, height: 38).clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text(Fmt.plural(n.send, "song")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if s.going.count > 5 { Text("and \(Fmt.plural(s.going.count - 5, "more album", "more albums"))").font(.caption).foregroundStyle(.secondary) }
                ForEach(s.pls.prefix(3), id: \.self) { p in
                    HStack(spacing: 10) {
                        Image(systemName: "music.note.list").frame(width: 38, height: 38).background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p["name"].string.isEmpty ? (p["rel"].string as NSString).lastPathComponent : p["name"].string).font(.callout.weight(.medium)).lineLimit(1)
                            Text(p["status"].string == "retire" ? "Old file, removed from the player" : "Playlist, " + Fmt.plural(p["tracks"].int, "song")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if s.pls.count > 3 { Text("and \(Fmt.plural(s.pls.count - 3, "more playlist"))").font(.caption).foregroundStyle(.secondary) }
                if s.going.isEmpty && s.pls.isEmpty && s.ready && done == nil {
                    Text("The bundle is empty. Press + on an album to put it in.").foregroundStyle(.secondary)
                }
            }
            if let done { Label(done, systemImage: "checkmark.circle.fill").foregroundStyle(Color.brandDeep) }
            ErrorText(message: error)
            if s.hasLib && !s.ready { Note(model.library.loading ? "Reading your music…" : "Your music folders could not be read. See the Music screen.") }
            if s.unticked > 0 {
                Note("\(Fmt.plural(s.unticked, "song")) on the player \(s.unticked == 1 ? "is" : "are") unticked. " + (options.remove ? "Only those Songbindle copied can be removed, and you are asked first." : "They stay there."))
            }
        }
    }

    /// The buttons, pinned at the bottom of the panel so they are always in view.
    @ViewBuilder private func actions(_ s: Snapshot) -> some View {
        if let r = running {
            if r.copying {
                Button { stop() } label: { Text(r.stopping ? "Stopping…" : "Stop").frame(maxWidth: .infinity) }
                    .controlSize(.large).disabled(r.stopping)
            } else {
                ProgressView().controlSize(.small)
            }
        } else {
            let n = s.cnt.send
            let canSend = n > 0 || (s.ready && s.hasLib && s.cnt.have > 0 && done == nil) || !s.pls.isEmpty || (s.unticked > 0 && options.remove)
            let label = n > 0 && !s.pls.isEmpty ? "Send \(Fmt.plural(n, "song")), \(Fmt.plural(s.pls.count, "playlist"))"
                : n > 0 ? "Send \(Fmt.plural(n, "song")) to player"
                : !s.pls.isEmpty ? "Send \(Fmt.plural(s.pls.count, "playlist"))"
                : canSend ? "Update the player" : "Nothing to send"
            Button { Task { await send() } } label: { Text(label).frame(maxWidth: .infinity) }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(.brandDeep)
                .disabled(!canSend || s.left < 0)
                .keyboardShortcut(.return, modifiers: [.command])
            Button("See every change first") { model.studyPlan = nil; model.showSend = false; model.screen = .changes }
                .buttonStyle(.link)
        }
    }

    // MARK: Send

    private func send() async {
        guard running == nil else { return }
        let root = model.root
        let lib = model.library
        let n = lib.key == root ? lib.count(lib.tracks).send : 0
        error = nil
        done = nil
        running = Run(text: "Checking what is new…")
        defer { running = nil }
        do {
            guard await lib.flush() else { throw CoreError(message: "Your ticks could not be saved, so nothing was sent.") }
            var sent: [String] = []
            var cleaned = 0
            if !model.settings["libraryFolders"].array.isEmpty {
                let o = options
                let p = try await Core.shared.call("SyncPlan", JSON(root), ["art": .bool(o.art), "embed": .bool(o.embed), "remove": .bool(o.remove), "rescan": false])
                if !p["fits"].bool || p["remove"].int > 0 {
                    model.studyPlan = nil
                    model.showSend = false; model.screen = .changes
                    return
                }
                if p["new"].int + p["changed"].int > 0 {
                    running = Run(text: "Copying…", copying: true)
                    try await Core.shared.call("SyncStartWith", p["id"], ["lyrics": false, "cover": false])
                    let st = await follow()
                    let r = st["result"]
                    lib.drop()
                    if !st["error"].isNull || r["cancelled"].bool || r["noSpace"].bool || r["failed"].int > 0 {
                        await model.refreshStorages()
                        model.syncOutcome = st
                        model.showSend = false; model.screen = .changes
                        return
                    }
                    cleaned = st["navidromeCleaned"].int
                    if let e = st["navidromeError"].stringOrNil { error = e }
                    let copied = r["copied"].int
                    if copied > 0 { sent.append(Fmt.plural(copied, "new file")) } else if n > 0 { sent.append(Fmt.plural(n, "song")) }
                    if p["changed"].int > 0 { sent.append(Fmt.plural(p["changed"].int, "changed file")) }
                }
            }
            running = Run(text: "Writing the playlists…", fraction: 1, detail: "The player’s songs are read first")
            let plan = try await Core.shared.call("ReviewPlan", JSON(root))
            model.scanned.insert(root)
            if plan["items"].array.contains(where: { ["new", "updated"].contains($0["status"].string) }) || !plan["retire"].array.isEmpty {
                let w = try await Core.shared.call("WritePlan", plan["id"])
                if !w["written"].array.isEmpty { sent.append(Fmt.plural(w["written"].array.count, "playlist")) }
                if !w["removed"].array.isEmpty { sent.append("removed \(Fmt.plural(w["removed"].array.count, "old playlist file"))") }
            }
            done = sent.isEmpty ? "The player already had everything."
                : "Sent " + sent.joined(separator: " and ") + "." + (cleaned > 0 ? " \(Fmt.plural(cleaned, "Navidrome download")) removed from this Mac." : "") + " Eject the player so it can rebuild its list of music."
        } catch {
            self.error = error.localizedDescription
        }
        lib.drop()
        await model.refreshStorages()
        model.changed()
        await model.refreshPendingPlaylists()
    }

    /// A copy started before the panel was (re)opened: show it, with Stop.
    private func resume() async {
        guard running == nil, let s = try? await Core.shared.call("SyncStatus"),
              ["copy", "remove", "lyrics", "art", "rescan"].contains(s["phase"].string) else { return }
        running = Run(text: "Copying…", copying: true)
        let st = await follow()
        running = nil
        if st["phase"].string == "done" {
            let r = st["result"]
            done = r["cancelled"].bool ? "The copy was stopped." : "The copy finished: \(Fmt.plural(r["copied"].int, "new file")) copied."
        }
        model.library.drop()
        await model.refreshStorages()
        model.changed()
        await model.refreshPendingPlaylists()
    }

    /// Shows the copy while it runs and returns its last status.
    private func follow() async -> JSON {
        while true {
            guard let s = try? await Core.shared.call("SyncStatus") else { return .null }
            let phase = s["phase"].string
            if phase == "done" || phase == "idle" { return s }
            let stopping = running?.stopping ?? false
            let p = s["progress"], ex = s["extras"]
            switch phase {
            case "lyrics", "art":
                running = Run(text: phase == "art" ? "Fetching covers…" : "Fetching lyrics…", fraction: ex["total"].double > 0 ? ex["done"].double / ex["total"].double : 0, detail: ex["current"].string, copying: true, stopping: stopping)
            case "rescan":
                running = Run(text: "Reading the player again…", fraction: 1)
            default:
                running = Run(text: "Copying \(Fmt.count(p["filesDone"].int)) of \(Fmt.count(p["filesTotal"].int)) files",
                              fraction: p["bytesTotal"].double > 0 ? p["bytesDone"].double / p["bytesTotal"].double : 0,
                              detail: (p["file"].string as NSString).lastPathComponent, copying: true, stopping: stopping)
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    private func stop() {
        running?.stopping = true
        run(model) { try await Core.shared.call("SyncCancel") }
    }

    /// Ejects the volume that holds the chosen storage (and so the whole player).
}

/// The used / about-to-be-added / free bar.
private struct Gauge: View {
    let used: Int64
    let adding: Int64
    let total: Int64
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let u = total > 0 ? CGFloat(Double(used) / Double(total)) * w : 0
            let a = total > 0 ? CGFloat(Double(adding) / Double(total)) * w : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                HStack(spacing: 0) {
                    Rectangle().fill(Color.secondary.opacity(0.6)).frame(width: max(0, u))
                    Rectangle().fill(Color.brand).frame(width: max(0, a))
                }.clipShape(Capsule())
            }
        }
        .frame(height: 10)
        .accessibilityLabel("\(Fmt.bytes(total - used)) free of \(Fmt.bytes(total))")
    }
}

/// The covers of what is about to go, fanned out (or an icon when nothing is).
private struct CoverStack: View {
    let albums: [PcAlbum]
    let hasPlaylists: Bool
    var body: some View {
        ZStack {
            if albums.isEmpty {
                Image(systemName: hasPlaylists ? "music.note.list" : "square.dashed")
                    .font(.system(size: 48)).foregroundStyle(.secondary)
            } else {
                ForEach(Array(albums.prefix(3).enumerated()), id: \.element.key) { i, a in
                    let count = min(albums.count, 3)
                    let angle = count == 1 ? 0.0 : Double(i - (count - 1) / 2) * 10 - (count == 2 ? 5 : 0)
                    CoverView(key: "pc|" + a.tracks[0].rel) { try await Core.shared.call("PcCover", JSON(a.tracks[0].rel)) }
                        .frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(radius: 3)
                        .rotationEffect(.degrees(angle))
                        .offset(x: CGFloat(angle) * 3.5)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 120)
    }
}
