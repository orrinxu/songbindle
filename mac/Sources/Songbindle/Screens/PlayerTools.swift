import SwiftUI

// Player tools, used by Playlists (the format check) and Settings (mods, the
// scrobbler log).

/// The scrobbler mod's log on a storage, sent to Last.fm on request.
struct ScrobbleLogCard: View {
    @Environment(AppModel.self) private var model
    let log: JSON
    @ViewState private var result: JSON = .null
    @ViewState private var busy = false
    @ViewState private var archived: String?
    @ViewState private var confirmArchive = false

    var body: some View {
        let l = log
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Scrobbler log (Last.fm)").bold()
                    Text(l["root"].string).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(busy ? "Sending…" : "Send \(Fmt.plural(l["plays"].int, "play")) to Last.fm") { send() }
                        .disabled(busy || l["plays"].int == 0 || !l["error"].isNull || !l["connected"].bool || (!result.isNull && result["error"].isNull))
                }
                Text("\(Fmt.plural(l["plays"].int, "listened play"))" + (l["skipped"].int > 0 ? " · \(Fmt.count(l["skipped"].int)) skipped (not sent)" : "") + (l["bad"].int > 0 ? " · \(Fmt.count(l["bad"].int)) unreadable" : ""))
                    .font(.callout.monospaced())
                ErrorText(message: l["error"].stringOrNil)
                if !l["connected"].bool {
                    HStack { Label("Not connected to Last.fm yet.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warn); Button("Open Settings") { model.screen = .settings } }
                }
                if !result.isNull {
                    Text("\(Fmt.count(result["accepted"].int)) of \(Fmt.count(result["sent"].int)) plays accepted" + (result["ignored"].int > 0 ? ", \(Fmt.count(result["ignored"].int)) ignored by Last.fm" : "") + ".")
                    ForEach(result["why"].strings, id: \.self) { Note($0) }
                    if let e = result["error"].stringOrNil { ErrorText(message: e + " The log was not changed; you can send it again.") }
                    if let archived { Label("Archived as \(archived)", systemImage: "checkmark") }
                    else if result["canArchive"].bool {
                        Button("Archive the log on the player…") { confirmArchive = true }
                        Note("Optional. Sending the same log again would only repeat plays Last.fm already has.")
                    }
                }
                Note("Written by the scrobbler mod on the player. Plays older than about two weeks may be ignored by Last.fm. To send plays to Navidrome instead, use the Plays tab on the Navidrome screen.")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
        .confirmationDialog("Rename .scrobbler.log on the player?", isPresented: $confirmArchive) {
            Button("Rename it") { run(model) { archived = try await Core.shared.call("ScrobbleArchive", l["root"]).string } }
        } message: { Text("Only that one file is renamed (with today’s date); the scrobbler starts a new log.") }
    }

    private func send() {
        busy = true
        Task {
            defer { busy = false }
            do { result = try await Core.shared.call("ScrobbleSend", log["root"]) } catch { model.show(error) }
        }
    }
}

// MARK: - Playlist format

/// The format check: write ten test playlists, look on the player, tick what worked, save.
struct FormatProbe: View {
    @Environment(AppModel.self) private var model
    @ViewState private var step = 1
    @ViewState private var variants: [JSON] = []
    @ViewState private var appeared: Set<String> = []
    @ViewState private var played: Set<String> = []
    @ViewState private var choice: JSON = .null
    @ViewState private var saved = false
    @ViewState private var removed: [String]?
    @ViewState private var error: String?
    @ViewState private var busy = false

    private let names = ["Write test playlists", "Eject and look", "Tick what worked", "Result"]

    var body: some View {
        if model.current == nil {
            NoStorageView()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 18) {
                        ForEach(names.indices, id: \.self) { i in
                            HStack(spacing: 6) {
                                Text("\(i + 1)").font(.caption.bold()).frame(width: 20, height: 20)
                                    .background(step > i + 1 ? Color.brand : step == i + 1 ? Color.brandDeep : Color.gray.opacity(0.3), in: Circle())
                                    .foregroundStyle(step >= i + 1 ? .white : .secondary)
                                Text(names[i]).foregroundStyle(step == i + 1 ? .primary : .secondary)
                            }
                        }
                    }
                    ErrorText(message: error)
                    switch step {
                    case 1: stepWrite
                    case 2: stepLook
                    case 3: stepTick
                    default: stepResult
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
            }
            .task(id: model.root) {
                step = 1; appeared = []; played = []; choice = .null; saved = false; removed = nil; error = nil
                variants = (try? await Core.shared.call("ProbeVariants", JSON(model.root)).array) ?? []
            }
        }
    }

    private var results: JSON {
        .array(variants.map { v in
            let id = v["id"].string
            return ["id": .string(id), "appeared": .bool(appeared.contains(id) || played.contains(id)), "played": .bool(played.contains(id))]
        })
    }

    private var stepWrite: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The player’s firmware does not say which playlist spelling it accepts. Songbindle writes \(variants.count) small test playlists to \(AppModel.storageName(model.current!)), each spelled differently and all listing the same three songs (one with an accented path, the deepest folder, the first song). You then see which ones play.")
                .foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(variants, id: \.self) { v in
                        HStack(alignment: .top) { Text(v["id"].string).bold().monospacedDigit().frame(width: 40, alignment: .leading); Text(v["about"].string) }.font(.callout)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            HStack {
                Button("Write \(variants.count) test playlists") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do { _ = try await Core.shared.call("ProbeWrite", JSON(model.root)); error = nil; step = 2 } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).tint(.brandDeep).disabled(busy || variants.isEmpty)
                Button("I already did this") { step = 3 }
            }
            Note("Only the test playlists and an answer sheet are written, and they are recorded so they can be removed.")
        }
    }

    private var stepLook: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The test playlists and SONGBINDLE PROBE KEY.txt are on the player. Now:")
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Eject the player (⏏ next to it in the sidebar) and unplug it.")
                Text("2. Let the player rebuild its database. It does this when it starts after a USB connection.")
                Text("3. On the player, open Playlists. For each test playlist, note whether it appears and whether its songs play.")
            }.foregroundStyle(.secondary)
            HStack { Button("Back") { step = 1 }; Button("I have looked at the player") { step = 3 }.buttonStyle(.borderedProminent).tint(.brandDeep) }
        }
    }

    private var stepTick: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("For each test playlist, tick whether it appeared in the player’s Playlists and whether its songs played.").foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow { Text("Test").bold(); Text("Spelling").bold(); Text("Appeared").bold(); Text("Played").bold() }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(variants, id: \.self) { v in
                    let id = v["id"].string
                    GridRow {
                        Text(id).monospacedDigit()
                        Text(v["about"].string).font(.callout)
                        Toggle("", isOn: Binding(get: { appeared.contains(id) || played.contains(id) }, set: { on in
                            if on { appeared.insert(id) } else { appeared.remove(id); played.remove(id) }
                        })).labelsHidden().gridColumnAlignment(.center)
                        Toggle("", isOn: Binding(get: { played.contains(id) }, set: { on in
                            if on { played.insert(id); appeared.insert(id) } else { played.remove(id) }
                        })).labelsHidden().gridColumnAlignment(.center)
                    }
                }
            }
            HStack {
                Button("Back") { step = 2 }
                Spacer()
                Button("See the result") {
                    Task {
                        do { choice = try await Core.shared.call("ProbeChoose", JSON(model.root), results); saved = false; error = nil; step = 4 } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).tint(.brandDeep)
            }
        }
    }

    private var stepResult: some View {
        let c = choice, s = c["style"]
        let dir = c["dir"].string == "" ? "the MUSIC folder" : c["dir"].string == "." ? "the drive root" : c["dir"].string
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("Test \(c["id"].string) is the one to use").font(.title3.weight(.semibold))
                Label(saved ? "Format set" : "Not saved yet", systemImage: saved ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(saved ? Color.brandDeep : Color.warn)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                    GridRow { Text("extension").foregroundStyle(.secondary); Text(s["ext"].string) }
                    GridRow { Text("byte-order mark").foregroundStyle(.secondary); Text(s["bom"].bool ? "yes" : "no") }
                    GridRow { Text("slashes").foregroundStyle(.secondary); Text(s["backslash"].bool ? "\\" : "/") }
                    GridRow { Text("paths").foregroundStyle(.secondary); Text(s["fromRoot"].bool ? "from the drive root" : "relative") }
                    GridRow { Text("extended").foregroundStyle(.secondary); Text(s["extended"].bool ? "yes" : "no") }
                    GridRow { Text("line ends").foregroundStyle(.secondary); Text(s["crlf"].bool ? "CRLF" : "LF") }
                    GridRow { Text("playlist folder").foregroundStyle(.secondary); Text(dir) }
                }.font(.callout.monospaced())
                ForEach(c["notes"].strings, id: \.self) { Note($0) }
                HStack {
                    Button("Back") { step = 3 }
                    Button(saved ? "Saved" : "Save as the format to use") {
                        Task {
                            do { _ = try await Core.shared.call("ProbeSave", JSON(model.root), results); saved = true; error = nil; await model.refreshPendingPlaylists() } catch { self.error = error.localizedDescription }
                        }
                    }.buttonStyle(.borderedProminent).tint(.brandDeep).disabled(saved)
                }
                if saved {
                    if let removed {
                        Note("Removed \(Fmt.plural(removed.count, "test file")) from the player.")
                    } else {
                        Button("Remove the test playlists from the player") {
                            Task {
                                do { removed = try await Core.shared.call("ProbeRemove", JSON(model.root)).strings; await model.refreshStorages() } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }
}

// MARK: - Mods

struct ModsView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var v: JSON = .null
    @ViewState private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error { ErrorText(message: error) }
                if v.isNull && error == nil { ProgressView("Looking at the connected storages").frame(maxWidth: .infinity) }
                if !v.isNull {
                    Label("Songbindle never downloads, ships or runs any installer, UPG or flasher. It only detects, describes, links and backs up.", systemImage: "exclamationmark.shield")
                        .foregroundStyle(Color.warn)
                    ForEach(v["mods"].array, id: \.self) { ModCard(m: $0) }
                    let f = v["firmware"]
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(f["title"].string).font(.title3.weight(.semibold))
                            Text(f["text"].string)
                            Label(f["warning"].string, systemImage: "xmark").foregroundStyle(Color.warn)
                            if let url = URL(string: f["link"].string) { Link(f["linkLabel"].string.isEmpty ? f["link"].string : f["linkLabel"].string, destination: url) }
                            Note(f["linkNote"].string)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
        }
        .task(id: "\(model.root)|\(model.generation)") {
            do { v = try await Core.shared.call("Mods"); error = nil } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ModCard: View {
    @Environment(AppModel.self) private var model
    let m: JSON
    @ViewState private var backedUp: String?

    var body: some View {
        let installed = m["state"].string == "installed"
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(m["name"].string).font(.title3.weight(.semibold))
                    Text("by " + m["author"].string).foregroundStyle(.secondary)
                    Spacer()
                    Label(installed ? "Installed" : m["state"].string == "cannot" ? "Can’t detect over USB" : "Not detected",
                          systemImage: installed ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.callout).foregroundStyle(installed ? Color.brandDeep : .secondary)
                }
                if let url = URL(string: m["link"].string) { Link(m["link"].string, destination: url).font(.callout) }
                Text("What it is").font(.caption).foregroundStyle(.secondary)
                Text(m["what"].string)
                Text("What it does").font(.caption).foregroundStyle(.secondary)
                Text(m["does"].string)
                ForEach(m["good"].strings, id: \.self) { Label($0, systemImage: "checkmark").foregroundStyle(Color.brandDeep) }
                ForEach(m["bad"].strings, id: \.self) { Label($0, systemImage: "xmark").foregroundStyle(Color.warn) }
                Note(m["detail"].string)
                if m["backup"].bool && installed, let root = m["where"].strings.first {
                    HStack {
                        Button("Back up wampy settings") {
                            run(model) { backedUp = try await Core.shared.call("ModsBackupWampy", JSON(root)).string }
                        }
                        if let backedUp { Text("Backed up to \(backedUp)").font(.caption).textSelection(.enabled) }
                    }
                    Note("Copies wampy/config.ini, wampy/bookmarks/ and the names of the skins to a folder on this Mac. Nothing is written to the player.")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }
}
