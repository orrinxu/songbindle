import SwiftUI

/// What will change: the plan behind Send, in full. Songs shows the sync plan
/// (or a Language Study plan, a copy in progress, or how the last copy ended);
/// Playlists shows what the playlist write would do. Nothing is written
/// until a button here or Send says so.
struct ChangesScreen: View {
    @Environment(AppModel.self) private var model
    enum Tab: String, CaseIterable { case songs = "Songs", playlists = "Playlists" }
    @ViewState private var tab: Tab = .songs

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { model.screen = .music } label: { Label("Back", systemImage: "chevron.left") }
                Text("What will change").font(.largeTitle.weight(.semibold))
                Spacer()
                Picker("", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).fixedSize()
            }
            if model.root.isEmpty {
                NoStorageView()
            } else if tab == .songs {
                SongChanges(showPlaylists: { tab = .playlists })
            } else {
                PlaylistChanges()
            }
        }
        .padding(24)
    }
}

// MARK: - Songs

private struct SongChanges: View {
    @Environment(AppModel.self) private var model
    let showPlaylists: () -> Void

    @ViewState private var plan: JSON = .null
    @ViewState private var status: JSON = .null
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var opts = Options()
    @ViewState private var seeded = false
    @ViewState private var confirmRemove = false
    @ViewState private var starting = false
    @ViewState private var planSeq = 0

    struct Options: Equatable {
        var art = true, embed = true, remove = false, lyrics = false, cover = false
    }

    private var online: Bool { model.settings["onlineLookups"].bool }
    private var phase: String { status["phase"].string }
    private var running: Bool { ["copy", "remove", "lyrics", "art", "rescan"].contains(phase) }

    var body: some View {
        Group {
            if running {
                RunningView(status: status)
            } else if let outcome = model.syncOutcome {
                DoneView(status: outcome, showPlaylists: showPlaylists) {
                    model.syncOutcome = nil
                    Task { await makePlan(rescan: false) }
                }
            } else if let study = model.studyPlan {
                StudyView(plan: study, start: { startStudy(study) }, cancel: { model.studyPlan = nil; Task { await makePlan(rescan: false) } })
            } else if let error {
                VStack(alignment: .leading, spacing: 10) {
                    ErrorText(message: error)
                    HStack {
                        Button("Open Settings") { model.screen = .settings }
                        Button("Try again") { Task { await makePlan(rescan: false) } }
                    }
                    Spacer()
                }
            } else if plan.isNull || loading {
                ProgressView("Comparing your music folders with the player. A big library takes a minute.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                planView
            }
        }
        .task(id: model.root) {
            if !seeded {
                let s = model.settings
                opts.art = s["syncArt"].isNull ? true : s["syncArt"].bool
                opts.embed = s["embedArt"].isNull ? true : s["embedArt"].bool
                opts.remove = s["syncRemove"].bool
                seeded = true
            }
            status = (try? await Core.shared.call("SyncStatus")) ?? .null
            if running { await follow() } else if model.studyPlan == nil && model.syncOutcome == nil { await makePlan(rescan: false) }
        }
        .onChange(of: opts) { _, _ in
            guard model.studyPlan == nil, model.syncOutcome == nil, !running else { return }
            Task { await makePlan(rescan: false) }
        }
    }

    private func makePlan(rescan: Bool) async {
        guard !model.settings["libraryFolders"].array.isEmpty else {
            error = "Add a music folder in Settings first."
            return
        }
        planSeq += 1
        let my = planSeq
        loading = true
        _ = await model.library.flush()
        do {
            let p = try await Core.shared.call("SyncPlan", JSON(model.root), ["art": .bool(opts.art), "embed": .bool(opts.embed), "remove": .bool(opts.remove), "rescan": .bool(rescan)])
            guard my == planSeq else { return } // a newer plan was asked for
            plan = p
            error = nil
        } catch {
            guard my == planSeq else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func start() {
        starting = true
        Task {
            defer { starting = false }
            do {
                try await Core.shared.call("SyncStartWith", plan["id"], ["lyrics": .bool(online && opts.lyrics), "cover": .bool(online && opts.cover)])
                await follow()
            } catch { model.show(error) }
        }
    }

    private func startStudy(_ p: JSON) {
        Task {
            do {
                try await Core.shared.call("SyncStart", p["id"])
                model.studyPlan = nil
                await follow()
            } catch { model.show(error) }
        }
    }

    /// Follows a copy until it ends, then shows how it ended.
    private func follow() async {
        while !Task.isCancelled {
            if let s = try? await Core.shared.call("SyncStatus") {
                status = s
                if s["phase"].string == "done" || s["phase"].string == "idle" { break }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if Task.isCancelled { return } // the screen closed; it picks the copy up again when it reopens
        let final = status
        model.library.drop()
        await model.refreshStorages()
        model.changed()
        await model.refreshPendingPlaylists()
        if final["phase"].string == "done" { model.syncOutcome = final }
    }

    // MARK: The plan

    private var planView: some View {
        let p = plan
        let pending = p["new"].int + p["changed"].int + p["remove"].int
        let copyN = p["new"].int + p["changed"].int
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        GroupBox("Where things go") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(p["libs"].strings, id: \.self) { l in
                                    Text(l + "  →  " + p["musicDir"].string + "/ (same folders below it)").font(.callout.monospaced()).textSelection(.enabled)
                                }
                                if !p["collisions"].array.isEmpty {
                                    Label("\(Fmt.plural(p["collisions"].array.count, "file")) would land on the same path on the player. Only the first folder’s file is used.", systemImage: "exclamationmark.triangle.fill")
                                        .foregroundStyle(Color.warn)
                                    ForEach(p["collisions"].array.prefix(5), id: \.self) { x in
                                        Text(p["musicDir"].string + "/" + x["rel"].string + "  ← not " + x["dropped"].string).font(.caption.monospaced())
                                    }
                                }
                                if let first = p["skipped"].array.first {
                                    Note("\(Fmt.plural(p["skipped"].array.count, "file")) cannot be synced (\(first["reason"].string): \(first["path"].string)\(p["skipped"].array.count > 1 ? ", …" : "")).")
                                }
                                if p["kept"].int > 0 {
                                    Note("\(Fmt.plural(p["kept"].int, "file")) from Navidrome \(p["kept"].int == 1 ? "was" : "were") removed from this Mac after reaching the player; \(p["kept"].int == 1 ? "it stays" : "they stay") on the player.")
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                        }
                        GroupBox("Options") {
                            VStack(alignment: .leading, spacing: 8) {
                                Toggle("Copy album art (cover.jpg, folder.jpg, *.png next to the songs)", isOn: $opts.art)
                                Toggle(isOn: $opts.embed) {
                                    Text("Embed cover art in the copies on the player")
                                    if p["options"]["embed"].bool {
                                        Text("\(Fmt.plural(p["embedTracks"].int, "track")) in this plan have a cover to embed (up to \(Fmt.size(p["embedBytes"].int64)) extra). Files on this Mac are never changed.")
                                    }
                                }
                                Toggle(isOn: $opts.remove) {
                                    Text("Remove from the player what is no longer on this Mac or no longer ticked")
                                    Text("Only files Songbindle copied, only inside \(p["musicDir"].string)/." + (p["removable"].int > 0 ? " Right now \(Fmt.plural(p["removable"].int, "copied file")) \(p["removable"].int == 1 ? "is" : "are") gone or unticked." : ""))
                                }
                                Toggle("Fetch missing lyrics for the albums being sent", isOn: $opts.lyrics).disabled(!online)
                                Toggle("Fetch missing cover art for the albums being sent", isOn: $opts.cover).disabled(!online)
                                if !online { Note("Online lookups are off in Settings, so lyrics and covers cannot be fetched.") }
                                if let b = p["removeBlocked"].stringOrNil {
                                    Label("Nothing will be removed: \(b).", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warn)
                                }
                                if p["orphaned"].int > 0 {
                                    Note("\(Fmt.plural(p["orphaned"].int, "file")) Songbindle copied came from a folder that is no longer a music folder; they are left alone.")
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                        }
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 28) {
                                count("New files", p["new"].int, .brandDeep)
                                count("Updated", p["changed"].int, .orange)
                                count("Already there", p["present"].int, .primary)
                                count("Left alone", p["foreign"].int, .secondary)
                                if p["options"]["remove"].bool { count("To remove", p["remove"].int, .warn, Fmt.size(p["removeBytes"].int64)) }
                            }
                            let extra = removeBits(p)
                            if p["options"]["remove"].bool && !extra.isEmpty {
                                Note("Removing the tracks also removes \(extra): lyrics and covers Songbindle downloaded, and folders left empty.")
                            }
                            ProgressView(value: p["free"].double > 0 ? min(1, p["need"].double / p["free"].double) : 1)
                                .tint(p["fits"].bool ? .brand : .warn)
                            Text("copying \(Fmt.size(p["copyBytes"].int64)) · \(Fmt.size(p["free"].int64)) free").font(.callout.monospaced())
                            if p["foreign"].int > 0 { Note("Left alone: a file with the same name is already on the player, was not copied by Songbindle and differs. It is never overwritten.") }
                            if !p["fits"].bool {
                                Label("This does not fit on the player. It needs \(Fmt.size(p["need"].int64)) and \(Fmt.size(p["free"].int64)) is free. Take something out of the bundle.", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Color.warn)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    }

                    GroupBox("What to copy") {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(Fmt.plural(p["selected"].int, "track")) selected").bold()
                                    + Text(p["unselected"].int > 0 ? " · \(Fmt.count(p["unselected"].int)) on this Mac not ticked" : "")
                                Note("Only ticked tracks are sent. New music starts unticked.")
                            }
                            Spacer()
                            Button("Change the selection") { model.screen = .music }
                        }.padding(4)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("The files").bold()
                                Spacer()
                                if !p["list"].array.isEmpty {
                                    Text("Showing \(p["list"].array.count)" + (p["more"].int > 0 ? " of \(p["list"].array.count + p["more"].int)" : "")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if p["list"].array.isEmpty {
                                Text("Nothing to copy: the player already has everything that is ticked.").foregroundStyle(.secondary).padding(.vertical, 12)
                            }
                            ForEach(p["list"].array, id: \.self) { i in FileLine(item: i) }
                        }.padding(4)
                    }
                }
                .padding(.bottom, 12)
            }
            Divider()
            HStack {
                Text(pending == 0 ? "Nothing will be copied." : "Nothing has been copied yet.").foregroundStyle(.secondary)
                Spacer()
                Button("Read the music folders again") { Task { await makePlan(rescan: true) } }
                Button(pending == 0 ? "Nothing to do" : copyN == 0 ? "Remove \(Fmt.plural(p["remove"].int, "file")) from the player" : "Copy \(Fmt.plural(copyN, "file")) (\(Fmt.size(p["copyBytes"].int64)))" + (p["remove"].int > 0 ? " and remove \(p["remove"].int)" : "")) {
                    if p["remove"].int > 0 { confirmRemove = true } else { start() }
                }
                .buttonStyle(.borderedProminent).tint(.brandDeep)
                .disabled(pending == 0 || !p["fits"].bool || starting)
            }
            .padding(.top, 10)
        }
        .confirmationDialog("Remove \(Fmt.plural(p["remove"].int, "track")) from the player?", isPresented: $confirmRemove) {
            Button("Copy and remove", role: .destructive) { start() }
        } message: {
            Text("They are files Songbindle copied or downloaded, and the tracks are gone from your music folders or no longer ticked." + (removeBits(p).isEmpty ? "" : " Also removed: \(removeBits(p))."))
        }
    }

    private func count(_ label: String, _ n: Int, _ color: Color, _ sub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(Fmt.count(n)).font(.title.weight(.semibold)).monospacedDigit().foregroundStyle(color)
            if let sub { Text(sub).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// "9 lyrics files, 2 covers, 3 empty folders": what goes along with removed tracks.
private func removeBits(_ p: JSON, lyrics: String = "removeLyrics", covers: String = "removeCovers", folders: String = "removeFolders") -> String {
    var bits: [String] = []
    if p[lyrics].int > 0 { bits.append(Fmt.plural(p[lyrics].int, "lyrics file")) }
    if p[covers].int > 0 { bits.append(Fmt.plural(p[covers].int, "cover")) }
    if p[folders].int > 0 { bits.append(Fmt.plural(p[folders].int, "empty folder")) }
    return bits.joined(separator: ", ")
}

/// One file of a sync plan: + new, ~ update, − remove, ≠ left alone, = already there.
private struct FileLine: View {
    let item: JSON
    var body: some View {
        let a = item["action"].string
        let (sym, color, word): (String, Color, String) = switch a {
        case "new": ("+", .brandDeep, "new")
        case "changed": ("~", .orange, "update")
        case "remove": ("−", .warn, "remove")
        case "foreign": ("≠", .secondary, "left alone")
        default: ("=", .secondary, "already there")
        }
        HStack {
            Text(sym).font(.body.monospaced().bold()).foregroundStyle(color).frame(width: 16)
            Text(item["dest"].string).font(.callout).lineLimit(1).truncationMode(.middle).help(item["dest"].string)
            Spacer()
            if item["kind"].string == "art" { Text("art").font(.caption).foregroundStyle(.secondary) }
            Text(word).font(.caption).foregroundStyle(color)
            Text(Fmt.size(item["size"].int64)).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
        }
    }
}

/// A copy in progress.
private struct RunningView: View {
    @Environment(AppModel.self) private var model
    let status: JSON
    @ViewState private var cancelling = false

    var body: some View {
        let phase = status["phase"].string
        let p = status["progress"], ex = status["extras"]
        let extras = phase == "lyrics" || phase == "art"
        let fraction: Double = extras ? (ex["total"].double > 0 ? ex["done"].double / ex["total"].double : 0)
            : p["bytesTotal"].double > 0 ? p["bytesDone"].double / p["bytesTotal"].double
            : p["filesTotal"].double > 0 ? p["filesDone"].double / p["filesTotal"].double : 0
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text(phase == "art" ? "Fetching cover art…" : phase == "lyrics" ? "Fetching lyrics…" : phase == "rescan" ? "Reading the player again…" : phase == "remove" ? "Removing files that are gone from this Mac…" : "Copying…")
                    .font(.title3.weight(.semibold))
                ProgressView(value: phase == "rescan" ? 1 : fraction)
                if extras {
                    Text("\(Fmt.count(ex["done"].int)) of \(Fmt.count(ex["total"].int)) \(phase == "art" ? "albums" : "tracks") · the copy is finished").foregroundStyle(.secondary)
                    Text(ex["current"].string).font(.callout.monospaced())
                } else if phase != "rescan" {
                    Text("\(Fmt.count(p["filesDone"].int)) of \(Fmt.count(p["filesTotal"].int)) files" + (phase == "copy" ? " · \(Fmt.size(p["bytesDone"].int64)) of \(Fmt.size(p["bytesTotal"].int64))" : "")).foregroundStyle(.secondary)
                    Text(p["file"].string).font(.callout.monospaced()).lineLimit(2)
                }
                Note("Each file is written under a temporary name, checked, then renamed. Stopping removes the file being copied and leaves everything already finished in place.")
                Button(cancelling ? "Stopping…" : "Stop") {
                    cancelling = true
                    run(model) { try await Core.shared.call("SyncCancel") }
                }.disabled(cancelling || phase == "rescan")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .frame(maxWidth: 760)
        Spacer()
    }
}

/// How the last copy ended.
private struct DoneView: View {
    let status: JSON
    let showPlaylists: () -> Void
    let again: () -> Void

    var body: some View {
        let r = status["result"]
        let failed = r["cancelled"].bool || r["noSpace"].bool || !status["error"].isNull || r["failed"].int > 0
        let head = r["cancelled"].bool ? "Stopped" : r["noSpace"].bool ? "The player is full" : !status["error"].isNull ? "Stopped" : r["failed"].int > 0 ? "Sent, with problems" : "Sent"
        var lines: [String] = []
        if r["copied"].int > 0 { lines.append(Fmt.plural(r["copied"].int, "new file") + " copied") }
        if r["updated"].int > 0 { lines.append("\(Fmt.count(r["updated"].int)) updated") }
        if r["removed"].int > 0 { lines.append("\(Fmt.count(r["removed"].int)) removed" + (removeBits(r, lyrics: "removedLyrics", covers: "removedCovers", folders: "removedFolders").isEmpty ? "" : " (+ " + removeBits(r, lyrics: "removedLyrics", covers: "removedCovers", folders: "removedFolders") + ")")) }
        if r["embedded"].int > 0 { lines.append("\(Fmt.count(r["embedded"].int)) \(r["embedded"].int == 1 ? "copy" : "copies") got embedded cover art") }
        if status["lateEmbedded"].int > 0 { lines.append("\(Fmt.count(status["lateEmbedded"].int)) got a fetched cover embedded") }
        if r["skipped"].int > 0 { lines.append("\(Fmt.count(r["skipped"].int)) left alone (changed on the player since the review)") }
        if r["failed"].int > 0 { lines.append("\(Fmt.count(r["failed"].int)) failed") }
        if status["navidromeCleaned"].int > 0 { lines.append(Fmt.plural(status["navidromeCleaned"].int, "Navidrome download") + " removed from this Mac") }
        return ScrollView { VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label(head, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.title3.weight(.semibold)).foregroundStyle(failed ? Color.warn : Color.brandDeep)
                    if lines.isEmpty { Text("Nothing was copied.") }
                    ForEach(lines, id: \.self) { Text($0) }
                    if r["bytes"].int64 > 0 { Note(Fmt.size(r["bytes"].int64) + " written.") }
                    if r["cancelled"].bool { Note("No partial file was left on the player, and the record of what Songbindle copied matches what is there.") }
                    ErrorText(message: status["error"].stringOrNil)
                    ErrorText(message: status["navidromeError"].stringOrNil)
                    ForEach(r["errors"].strings.prefix(8), id: \.self) { Text($0).font(.caption).foregroundStyle(Color.warn) }
                    let notes = r["embedNotes"].array + status["lateEmbedNotes"].array
                    if !notes.isEmpty {
                        DisclosureGroup("\(Fmt.plural(notes.count, "track")) without embedded art from this send") {
                            ForEach(notes.prefix(40), id: \.self) { n in Text(n["path"].string + " — " + n["reason"].string).font(.caption.monospaced()) }
                        }
                    }
                    Note("The player’s library has been read again. Playlists only list files that exist, so write them now.")
                    HStack {
                        Button("Review and write the playlists…") { showPlaylists() }.buttonStyle(.borderedProminent).tint(.brandDeep)
                        Button("Plan again") { again() }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
        }
        .frame(maxWidth: 760, alignment: .leading) }
    }
}

/// "Send to Language Study": copy chosen tracks into the LEARNING folder.
private struct StudyView: View {
    let plan: JSON
    let start: () -> Void
    let cancel: () -> Void
    @ViewState private var started = false
    var body: some View {
        let p = plan
        let n = p["new"].int + p["changed"].int
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Send to Language Study") {
                VStack(alignment: .leading, spacing: 10) {
                    Note("Copies the chosen tracks into the \(p["musicDir"].string) folder at the root of this storage, where the player’s Language Study feature looks. The originals stay where they are; only files Songbindle copied are ever replaced.")
                    HStack(spacing: 28) {
                        ForEach([("New", p["new"].int), ("Updated", p["changed"].int), ("Already there", p["present"].int), ("Left alone", p["foreign"].int)], id: \.0) { label, v in
                            VStack(alignment: .leading) {
                                Text(label).font(.caption).foregroundStyle(.secondary)
                                Text(Fmt.count(v)).font(.title.weight(.semibold)).monospacedDigit()
                            }
                        }
                    }
                    Text("copying \(Fmt.size(p["copyBytes"].int64)) · \(Fmt.size(p["free"].int64)) free").font(.callout.monospaced())
                    if !p["fits"].bool { Label("This does not fit on the player.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warn) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            GroupBox {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(p["list"].array, id: \.self) { FileLine(item: $0) }
                    }
                }.frame(maxHeight: 320)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button(n == 0 ? "Nothing to copy" : "Copy \(Fmt.plural(n, "file")) to \(p["musicDir"].string) (\(Fmt.size(p["copyBytes"].int64)))") { started = true; start() }
                    .buttonStyle(.borderedProminent).tint(.brandDeep).disabled(n == 0 || !p["fits"].bool || started)
            }
            Spacer()
        }
        .frame(maxWidth: 820, alignment: .leading)
    }
}

// MARK: - Playlists

private struct PlaylistChanges: View {
    @Environment(AppModel.self) private var model
    @ViewState private var plan: JSON = .null
    @ViewState private var error: String?
    @ViewState private var loading = false
    @ViewState private var written: String?
    @ViewState private var writing = false

    private let groups: [(String, String, String, Color)] = [
        ("new", "New", "+", .brandDeep), ("updated", "Updated", "~", .orange), ("unchanged", "Unchanged", "=", .secondary),
        ("blocked", "Not written: name taken", "≠", .warn), ("clash", "Not written: two rules, one file", "≠", .warn),
        ("empty", "Skipped: no track matches", "–", .secondary), ("off", "Not ticked: not written", "–", .secondary),
    ]

    var body: some View {
        Group {
            if let error {
                VStack(alignment: .leading) { ErrorText(message: error); Button("Try again") { Task { await load() } }; Spacer() }
            } else if plan.isNull || loading {
                ProgressView("Comparing your playlists with the player. Reading tags the first time can take a minute.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .task(id: model.root) { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            plan = try await Core.shared.call("ReviewPlan", JSON(model.root))
            model.scanned.insert(model.root)
            model.pendingPlaylists = plan["items"].array.filter { ["new", "updated"].contains($0["status"].string) }
            model.pendingFor = model.root
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private var content: some View {
        let p = plan
        let items = p["items"].array
        let retire = p["retire"].array
        let pending = items.filter { ["new", "updated"].contains($0["status"].string) }.count + retire.count
        let s = p["style"]
        let styleText = [s["ext"].string, s["bom"].bool ? "BOM" : "no BOM", s["fromRoot"].bool ? "paths from root" : "relative", s["backslash"].bool ? "\\" : "/", s["extended"].bool ? "extended" : "plain", s["crlf"].bool ? "CRLF" : "LF"].joined(separator: ", ")
        return VStack(spacing: 0) {
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        if items.isEmpty {
                            Text("No playlists to write. Make one on the Playlists screen.").foregroundStyle(.secondary)
                        }
                        ForEach(groups, id: \.0) { st, label, sym, color in
                            let its = items.filter { $0["status"].string == st }
                            if !its.isEmpty {
                                GroupBox {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack { Text(label).foregroundStyle(color).bold(); Text(Fmt.plural(its.count, "file")).foregroundStyle(.secondary) }
                                        ForEach(its, id: \.self) { i in
                                            HStack {
                                                Text(sym).font(.body.monospaced().bold()).foregroundStyle(color).frame(width: 16)
                                                Text((i["rel"].string as NSString).lastPathComponent).lineLimit(1).help(i["rel"].string)
                                                Spacer()
                                                if !i["kind"].string.isEmpty && i["kind"].string != "smart" {
                                                    Text(i["kind"].string == "taste" ? "from a song list" : "by hand").font(.caption).foregroundStyle(.secondary)
                                                }
                                                if i["missing"].int > 0 { Text("\(i["missing"].int) not on drive").font(.caption).foregroundStyle(Color.warn) }
                                                if st != "empty" && st != "off" { Text(Fmt.plural(i["tracks"].int, "track")).font(.caption).monospacedDigit() }
                                                if i["cut"].bool { Text("Cut at 999 (\(Fmt.count(i["matched"].int)))").font(.caption).foregroundStyle(Color.warn) }
                                            }
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        if !retire.isEmpty {
                            GroupBox {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Removed: \(Fmt.plural(retire.count, "old playlist file"))").bold().foregroundStyle(Color.warn)
                                    ForEach(retire, id: \.self) { f in Text(f["name"].string).font(.callout).foregroundStyle(.secondary).help(f["rel"].string) }
                                    Note("Songbindle wrote these for playlists that were renamed or deleted since. Only files Songbindle wrote are ever removed.")
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                            }
                        }
                        GroupBox {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Not touched: \(Fmt.plural(p["foreign"].array.count, "playlist")) Songbindle did not write").bold()
                                ForEach(p["foreign"].array, id: \.self) { f in Text(f["name"].string).font(.callout).foregroundStyle(.secondary) }
                                Note("A playlist of yours with the same name as one of these is not written.")
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                        }
                        GroupBox("Summary") {
                            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                                GridRow { Text("writes").foregroundStyle(.secondary); Text("\(Fmt.plural(pending, "file")) in \(p["dir"].string.isEmpty ? "(drive root)" : p["dir"].string + "/")") }
                                GridRow { Text("record").foregroundStyle(.secondary); Text(".songbindle.json updated") }
                                GridRow { Text("style").foregroundStyle(.secondary); Text(styleText) }
                                GridRow { Text("music files").foregroundStyle(.secondary); Text("never modified") }
                            }.font(.callout.monospaced()).padding(4)
                        }
                    }.frame(width: 340)
                }
            }
            Divider()
            HStack {
                Text(written ?? "Nothing has been written yet.").foregroundStyle(.secondary)
                Spacer()
                Button("Review again") { written = nil; Task { await load() } }
                Button(pending > 0 ? "Write \(Fmt.plural(pending, "change"))" : "Nothing to write") {
                    writing = true
                    Task {
                        defer { writing = false }
                        do {
                            let r = try await Core.shared.call("WritePlan", p["id"])
                            written = "Wrote \(Fmt.plural(r["written"].array.count, "playlist"))" + (r["removed"].array.isEmpty ? "" : " and removed \(Fmt.plural(r["removed"].array.count, "old file"))") + ". Eject the player and let it rebuild its database."
                            await load()
                            await model.refreshStorages()
                        } catch { model.show(error) }
                    }
                }
                .buttonStyle(.borderedProminent).tint(.brandDeep).disabled(pending == 0 || writing)
            }.padding(.top, 10)
        }
    }
}
