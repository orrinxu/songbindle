import SwiftUI

/// Lyrics and covers: adds .lrc lyrics and a missing cover.jpg next to the
/// tracks of the player or of a music folder on this Mac. Reading what is
/// missing writes nothing; fetching asks LRCLIB and MusicBrainz, and only when
/// online lookups are on. Audio files are never changed.
struct LyricsScreen: View {
    @Environment(AppModel.self) private var model
    @ViewState private var target = ""
    @ViewState private var plan: JSON = .null
    @ViewState private var status: JSON = .null
    @ViewState private var error: String?
    @ViewState private var loading = false
    @ViewState private var lyrics = true
    @ViewState private var cover = true
    @ViewState private var showDone = false
    @ViewState private var cancelling = false

    private static let privacy = "Only the artist, album and track names, and the track’s length when it can be read, are sent to LRCLIB (lyrics) and to MusicBrainz and the Cover Art Archive (covers). No audio, no file, no folder path and no account. Answers, including “not found”, are kept on this Mac for about 30 days."

    private var targets: [(root: String, label: String)] {
        model.storages.map { ($0["root"].string, "Player: " + AppModel.storageName($0)) }
            + model.settings["libraryFolders"].array.filter { $0["ok"].bool }.map { ($0["path"].string, "On this Mac: " + ($0["path"].string as NSString).abbreviatingWithTildeInPath) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Lyrics and covers").font(.largeTitle.weight(.semibold))
                Spacer()
                if !targets.isEmpty {
                    Picker("Where", selection: $target) { ForEach(targets, id: \.root) { Text($0.label).tag($0.root) } }
                        .fixedSize().disabled(running)
                }
            }
            if targets.isEmpty {
                ContentUnavailableView {
                    Label("Nothing to work on", systemImage: "music.note.list")
                } description: {
                    Text("Connect the player, or add a music folder in Settings.")
                } actions: { Button("Open Settings") { model.screen = .settings } }
            } else if running {
                running(status)
            } else if showDone, status["phase"].string == "done" {
                done(status)
            } else if let error {
                VStack(alignment: .leading) { ErrorText(message: error); Button("Try again") { Task { await scan() } }; Spacer() }
            } else if plan.isNull || loading {
                ProgressView("Reading the tracks. A big folder takes a minute.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                planView
            }
        }
        .padding(24)
        .task(id: targets.map(\.root)) {
            if !targets.contains(where: { $0.root == target }) {
                target = targets.first(where: { $0.root == model.root })?.root ?? targets.first?.root ?? ""
            }
            status = (try? await Core.shared.call("ExtrasStatus")) ?? .null
            if running { await follow() }
        }
        .task(id: target) {
            guard !target.isEmpty, !running else { return }
            showDone = false
            await scan()
        }
    }

    private var running: Bool { status["phase"].string == "run" }

    private func scan() async {
        let want = target
        loading = true
        plan = .null
        do {
            let p = try await Core.shared.call("ExtrasPlan", JSON(want))
            guard want == target else { return } // another folder was chosen meanwhile
            plan = p
            error = nil
        } catch {
            guard want == target else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func follow() async {
        cancelling = false
        while !Task.isCancelled {
            if let s = try? await Core.shared.call("ExtrasStatus") {
                status = s
                if s["phase"].string != "run" { break }
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
        if Task.isCancelled { return } // the screen closed; it picks the run up again when it reopens
        showDone = true
        plan = .null
    }

    // MARK: Plan

    private var planView: some View {
        let p = plan
        let online = p["online"].bool
        let nl = lyrics ? p["lyricsNeed"].int : 0, na = cover ? p["artNeed"].int : 0
        let label = !online ? "Turn on online lookups first" : nl + na == 0 ? "Nothing to fetch"
            : "Fetch " + [nl > 0 ? "lyrics for \(Fmt.plural(nl, "track"))" : "", na > 0 ? "covers for \(Fmt.plural(na, "album"))" : ""].filter { !$0.isEmpty }.joined(separator: " and ")
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        GroupBox("What to fetch") {
                            VStack(alignment: .leading, spacing: 10) {
                                Toggle(isOn: $lyrics) {
                                    Text("Lyrics")
                                    Text("Saved as a .lrc file next to the track (synced when LRCLIB has it, plain text otherwise). A .lrc you already have is never replaced.")
                                }
                                Toggle(isOn: $cover) {
                                    Text("Missing covers")
                                    Text("For albums without art only: the front cover from MusicBrainz and the Cover Art Archive, saved as cover.jpg. Only a confident match is used; an existing picture is never replaced.")
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                        }
                        GroupBox("Privacy") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(Self.privacy).font(.callout).foregroundStyle(.secondary)
                                if !online {
                                    Label("Online lookups are off, so nothing is sent anywhere.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warn)
                                    Button("Open Settings") { model.screen = .settings }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                        }
                    }
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 28) {
                                count("Tracks", p["tracks"].int)
                                count("Have lyrics", p["lyricsHave"].int)
                                count("Without lyrics", p["lyricsNeed"].int, .brandDeep)
                                count("Cannot be looked up", p["lyricsUntagged"].int, .secondary)
                            }
                            HStack(spacing: 28) {
                                count("Albums", p["albums"].int)
                                count("Have a cover", p["artHave"].int)
                                count("Without a cover", p["artNeed"].int, .brandDeep)
                                count("Cannot be looked up", p["artUntagged"].int, .secondary)
                            }
                            Note("Tracks with no artist or title tag cannot be looked up. An album is a folder with tracks; it has a cover if a .jpg or .png is in the folder or a track carries a picture.")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    }
                    ArtCheckBox(root: target, embed: model.settings["embedArt"].isNull ? true : model.settings["embedArt"].bool)
                    list("Tracks without lyrics", p["needLyrics"].array, more: p["moreLyrics"].int, empty: "Every track that can be looked up already has lyrics.") { i in
                        HStack { Text(i["label"].string).lineLimit(1); Spacer(); Text(i["path"].string).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    }
                    list("Albums without a cover", p["needArt"].array + p["untaggedArt"].array, more: p["moreArt"].int, empty: "Every album already has a cover.") { i in
                        HStack {
                            Text(i["label"].string).lineLimit(1)
                            Spacer()
                            if !i["reason"].string.isEmpty { Text(i["reason"].string).font(.caption).foregroundStyle(Color.warn) }
                            else { Text(i["path"].string.isEmpty ? "(top folder)" : i["path"].string).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
            Divider()
            HStack {
                Text(!online ? "Nothing is sent: online lookups are off." : nl + na == 0 ? "" : "Nothing has been fetched yet.").foregroundStyle(.secondary)
                Spacer()
                Button("Read the folder again") { Task { await scan() } }
                Button(label) {
                    run(model) {
                        try await Core.shared.call("ExtrasStart", p["id"], ["lyrics": .bool(lyrics), "cover": .bool(cover)])
                        status = try await Core.shared.call("ExtrasStatus")
                        await follow()
                    }
                }
                .buttonStyle(.borderedProminent).tint(.brandDeep).disabled(!online || nl + na == 0)
            }
            .padding(.top, 10)
        }
    }

    private func count(_ label: String, _ n: Int, _ color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(Fmt.count(n)).font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(color)
        }
    }

    private func list<Row: View>(_ title: String, _ items: [JSON], more: Int, empty: String, @ViewBuilder row: @escaping (JSON) -> Row) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).bold()
                    Spacer()
                    if !items.isEmpty { Text("Showing \(items.count)" + (more > 0 ? " of \(Fmt.count(items.count + more))" : "")).font(.caption).foregroundStyle(.secondary) }
                }
                if items.isEmpty { Text(empty).foregroundStyle(.secondary).padding(.vertical, 8) }
                ForEach(items.prefix(200), id: \.self) { row($0) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    // MARK: Running, done

    private func running(_ s: JSON) -> some View {
        let pr = s["progress"]
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text(pr["phase"].string == "art" ? "Fetching covers…" : "Fetching lyrics…").font(.title3.weight(.semibold))
                ProgressView(value: pr["total"].double > 0 ? pr["done"].double / pr["total"].double : 0)
                Text("\(Fmt.count(pr["done"].int)) of \(Fmt.count(pr["total"].int)) \(pr["phase"].string == "art" ? "albums" : "tracks")").foregroundStyle(.secondary)
                Text(pr["current"].string).font(.callout.monospaced()).lineLimit(2)
                Note("Stopping finishes the item being looked up. Files already added stay.")
                Button(cancelling ? "Stopping…" : "Stop") { cancelling = true; run(model) { try await Core.shared.call("ExtrasCancel") } }
                    .disabled(cancelling)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .frame(maxWidth: 760, maxHeight: .infinity, alignment: .top)
    }

    private func done(_ s: JSON) -> some View {
        let r = s["result"]
        let bad = r["cancelled"].bool || !s["error"].isNull
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(r["cancelled"].bool ? "Stopped" : !s["error"].isNull ? "Stopped" : "Finished", systemImage: bad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.title3.weight(.semibold)).foregroundStyle(bad ? Color.warn : Color.brandDeep)
                ErrorText(message: s["error"].stringOrNil)
                HStack(spacing: 28) {
                    count("Lyrics found", r["lyricsFound"].int, .brandDeep)
                    count("Not found", r["lyricsNotFound"].int, .secondary)
                    count("Skipped", r["lyricsSkipped"].int, .secondary)
                }
                if r["artFound"].int + r["artNotFound"].int + r["artSkipped"].int > 0 {
                    HStack(spacing: 28) {
                        count("Covers found", r["artFound"].int, .brandDeep)
                        count("Not found", r["artNotFound"].int, .secondary)
                        count("Skipped", r["artSkipped"].int, .secondary)
                    }
                }
                let un = r["unmatched"].array
                if !un.isEmpty {
                    GroupBox("Not matched (\(Fmt.count(un.count + r["unmatchedMore"].int)))") {
                        VStack(alignment: .leading, spacing: 3) { ForEach(un, id: \.self) { entry($0) } }.padding(4)
                    }
                }
                let fd = r["found"].array
                if !fd.isEmpty {
                    DisclosureGroup("Added (\(Fmt.count(r["lyricsFound"].int + r["artFound"].int)))") {
                        VStack(alignment: .leading, spacing: 3) { ForEach(fd, id: \.self) { entry($0) } }
                    }
                }
                Note("Only .lrc and cover.jpg files were added next to the music. No audio file was changed.")
                Button("Check again") { showDone = false; Task { await scan() } }
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
    }

    private func entry(_ e: JSON) -> some View {
        HStack {
            Text(e["label"].string.isEmpty ? e["path"].string : e["label"].string).lineLimit(1).help(e["path"].string)
            Spacer()
            if !e["detail"].string.isEmpty { Text(e["detail"].string).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Text(e["status"].string == "notfound" ? "not found" : e["status"].string).font(.caption)
                .foregroundStyle(e["status"].string == "found" ? Color.brandDeep : e["status"].string == "notfound" ? .secondary : Color.warn)
        }.font(.callout)
    }
}

/// "Art & lyrics check": a read-only look at a folder. The player is reported
/// to show only art embedded in the file, as baseline JPEG or plain PNG.
struct ArtCheckBox: View {
    @Environment(AppModel.self) private var model
    let root: String
    let embed: Bool
    @ViewState private var report: JSON = .null
    @ViewState private var busy = false
    @ViewState private var error: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Art and lyrics check").bold()
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Run the check") {
                        busy = true
                        let want = root
                        Task {
                            defer { busy = false }
                            do {
                                let r = try await Core.shared.call("ArtCheck", JSON(want), JSON(embed))
                                if want == root { report = r; error = nil }
                            } catch { if want == root { self.error = error.localizedDescription } }
                        }
                    }.disabled(busy)
                }
                Note("Flags tracks with no embedded art, progressive JPEG art (reported by A55 owners not to show), malformed .lrc files and .lrc files that match no track. Nothing is written.")
                ErrorText(message: error)
                if !report.isNull { reportView(report) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
        .onChange(of: root) { _, _ in report = .null; error = nil }
    }

    @ViewBuilder private func reportView(_ r: JSON) -> some View {
        Text("\(Fmt.plural(r["tracks"].int, "track")) · \(Fmt.count(r["lrcFiles"].int)) .lrc files" + (r["willFix"].int > 0 ? " · \(Fmt.count(r["willFix"].int)) will be fixed in the copy" : ""))
            .font(.callout.monospaced())
        section("with no embedded art", r["noArtN"].int, r["noArt"].array, ok: "Every checked track has embedded art.") { i in item(i) }
        section("with progressive JPEG art", r["progressiveN"].int, r["progressive"].array, ok: "No progressive JPEG art.") { i in item(i) }
        section("malformed .lrc files", r["badLrcN"].int, r["badLrc"].array, ok: "No malformed .lrc files.") { f in
            VStack(alignment: .leading, spacing: 1) {
                Text(f["path"].string).font(.callout).lineLimit(1).truncationMode(.middle)
                ForEach(f["problems"].array.prefix(4), id: \.self) { p in
                    Text((p["line"].int > 0 ? "line \(p["line"].int): " : "") + p["message"].string + (p["text"].string.isEmpty ? "" : " “\(p["text"].string)”") + ". " + p["hint"].string)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        section(".lrc files that match no track", r["orphanN"].int, r["orphans"].array, ok: "Every .lrc file matches a track.") { o in
            VStack(alignment: .leading, spacing: 1) {
                Text(o["path"].string).font(.callout).lineLimit(1).truncationMode(.middle)
                Text(o["hint"].string).font(.caption).foregroundStyle(.secondary)
            }
        }
        if r["notChecked"].int > 0 {
            Note("\(Fmt.plural(r["notChecked"].int, "track")) in other formats (not FLAC, MP3 or M4A) were not checked for art.")
        }
    }

    private func item(_ i: JSON) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(i["path"].string).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(i["fixed"].bool ? "fixed in the copy" : "needs a fix").font(.caption).foregroundStyle(i["fixed"].bool ? Color.brandDeep : Color.warn)
            }
            Text(i["detail"].string + ". " + i["hint"].string).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func section<Row: View>(_ title: String, _ n: Int, _ rows: [JSON], ok: String, @ViewBuilder row: @escaping (JSON) -> Row) -> some View {
        if n == 0 {
            Label(ok, systemImage: "checkmark").font(.callout).foregroundStyle(.secondary)
        } else {
            DisclosureGroup("\(Fmt.count(n)) \(title)") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows.prefix(60), id: \.self) { row($0) }
                    if n > min(60, rows.count) { Text("+ \(Fmt.count(n - min(60, rows.count))) more").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}
