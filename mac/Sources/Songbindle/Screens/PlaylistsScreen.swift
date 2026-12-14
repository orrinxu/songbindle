import SwiftUI

/// Playlists: every playlist in one list on the left (by a rule and by hand),
/// the chosen one on the right. Only ticked playlists are written to the player.
struct PlaylistsScreen: View {
    @Environment(AppModel.self) private var model

    enum Sel: Hashable { case rule(Int), manual(String), new, importing, songList }

    @ViewState private var fields: [FieldSpec] = []
    @ViewState private var rules: [RuleDraft] = []
    @ViewState private var saved: [RuleDraft] = []
    @ViewState private var manual: [JSON] = []
    @ViewState private var sel: Sel?
    @ViewState private var info: [String: ListInfo] = [:]
    @ViewState private var loading = true
    @ViewState private var error: String?
    @ViewState private var styleSet = true
    @ViewState private var checkingFormat = false
    @ViewState private var saving: Task<Void, Never>?

    private var hasDrive: Bool { model.current != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Playlists").font(.largeTitle.weight(.semibold))
                Spacer()
                Button("From a song list…") { sel = .songList }
                Button("New playlist") { sel = .new }.buttonStyle(.borderedProminent).tint(.brandDeep)
            }
            .padding([.horizontal, .top], 24).padding(.bottom, 12)
            if !styleSet && hasDrive {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "questionmark.diamond.fill").foregroundStyle(Color.warn).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Playlist format not checked on this player").bold()
                        Text("Sony doesn’t say which playlist spelling the A55 accepts. Until you check, playlists use a best guess and might not show up. It takes one eject and a look at the player.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check the format") { checkingFormat = true }.buttonStyle(.borderedProminent).tint(.brandDeep)
                }
                .padding(12)
                .background(Color.warn.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 24).padding(.bottom, 12)
            }
            if let error {
                VStack(alignment: .leading) { ErrorText(message: error); Spacer() }.padding(24)
            } else if loading {
                ProgressView(model.scanned.contains(model.root) || !hasDrive ? "Loading" : "Reading the player’s songs. A big library takes a minute the first time.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    sidebar.frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
                    detail.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: "\(model.root)|\(model.generation)") { await load() }
        .sheet(isPresented: $checkingFormat, onDismiss: { Task { await load() } }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Playlist format").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Done") { checkingFormat = false }.keyboardShortcut(.defaultAction)
                }
                FormatProbe()
            }
            .padding(20)
            .frame(width: 780, height: 620)
        }
    }

    // MARK: Loading

    private func load() async {
        do {
            if fields.isEmpty { fields = try await Core.shared.call("Fields").array.map(FieldSpec.init) }
            let rv = try await Core.shared.call("Rules")
            // Edits not saved yet survive a reload of the list.
            styleSet = !rv["file"]["style"].isNull
            let fresh = rv["file"]["playlists"].array.map(RuleDraft.init)
            if rules == saved { rules = fresh }
            saved = fresh
        } catch {
            self.error = error.localizedDescription
            loading = false
            return
        }
        if hasDrive {
            manual = (try? await Core.shared.call("ManualList", JSON(model.root)).array) ?? []
            model.scanned.insert(model.root)
        } else {
            manual = []
        }
        loading = false
        pickDefault()
        await counts()
    }

    private func pickDefault() {
        switch sel {
        case .rule(let i) where rules.indices.contains(i): return
        case .manual(let id) where manual.contains(where: { $0["id"].string == id }): return
        case .new, .importing, .songList: return
        default: break
        }
        if !rules.isEmpty { sel = .rule(0) } else if let m = manual.first { sel = .manual(m["id"].string) } else { sel = .new }
    }

    /// Counts and covers for the list, one playlist after the other.
    private func counts() async {
        guard hasDrive else { return }
        for (i, r) in rules.enumerated() where info["s\(i)"] == nil {
            if let pv = try? await Core.shared.call("PreviewRule", JSON(model.root), r.json) {
                info["s\(i)"] = ListInfo(n: pv["kept"].int, over: pv["over"].bool, tracks: pv["sample"].array)
            }
        }
        for m in manual where info["m" + m["id"].string] == nil {
            await manualInfo(m["id"].string)
        }
    }

    private func manualInfo(_ id: String) async {
        if let v = try? await Core.shared.call("ManualGet", JSON(model.root), JSON(id)) {
            info["m" + id] = ListInfo(n: v["count"].int, over: false, tracks: v["entries"].array.filter { !$0["path"].string.isEmpty && !$0["missing"].bool })
        }
    }

    private func refreshManual() async {
        manual = (try? await Core.shared.call("ManualList", JSON(model.root)).array) ?? []
        if case .manual(let id) = sel { await manualInfo(id) }
        await model.refreshPendingPlaylists()
    }

    // MARK: The list

    private var sidebar: some View {
        let keys = rules.indices.map { ("s\($0)", rules[$0].off) } + manual.map { ("m" + $0["id"].string, $0["off"].bool) }
        let on = keys.filter { !$0.1 }.count
        return VStack(alignment: .leading, spacing: 0) {
            if !keys.isEmpty {
                HStack {
                    Text("\(on) of \(Fmt.plural(keys.count, "playlist")) ticked to send").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu("Ticks") {
                        Button("Tick all") { tick(keys.map(\.0), true) }.disabled(on == keys.count)
                        Button("Untick all") { tick(keys.map(\.0), false) }.disabled(on == 0)
                    }.menuStyle(.borderlessButton).fixedSize()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            List(selection: $sel) {
                if !rules.isEmpty {
                    Section("By a rule") {
                        ForEach(rules.indices, id: \.self) { i in
                            row(key: "s\(i)", name: rules[i].name, sub: "", off: rules[i].off).tag(Sel.rule(i))
                        }
                    }
                }
                if !manual.isEmpty {
                    Section("By hand") {
                        ForEach(manual, id: \.self) { m in
                            row(key: "m" + m["id"].string, name: m["name"].string, sub: m["origin"].string == "navidrome" ? "from Navidrome" : m["origin"].string == "import" ? "copied from the player" : "", off: m["off"].bool)
                                .tag(Sel.manual(m["id"].string))
                        }
                    }
                }
                if rules.isEmpty && manual.isEmpty {
                    Text("No playlists yet.").foregroundStyle(.secondary)
                }
            }
            .listStyle(.sidebar)
            if hasDrive {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Button { sel = .importing } label: { Label("Copy one from the player", systemImage: "square.and.arrow.down") }
                        .buttonStyle(.borderless)
                    Button { checkingFormat = true } label: {
                        Label(styleSet ? "Format checked · check again" : "Check the playlist format", systemImage: styleSet ? "checkmark.seal" : "questionmark.diamond")
                    }
                    .buttonStyle(.borderless).foregroundStyle(styleSet ? .secondary : Color.warn)
                }.padding(12)
            }
        }
    }

    private func row(key: String, name: String, sub: String, off: Bool) -> some View {
        let inf = info[key]
        let detail = [inf.map { Fmt.plural($0.n, "song") + ($0.over ? ", too many" : "") }, sub.isEmpty ? nil : sub].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { !off }, set: { tick([key], $0) }))
                .toggleStyle(.checkbox).labelsHidden().help("Send this playlist to the player")
            Mosaic(root: model.root, tracks: inf?.tracks ?? [])
            VStack(alignment: .leading, spacing: 1) {
                Text(name.isEmpty ? "(no name)" : name).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .opacity(off ? 0.55 : 1)
        .padding(.vertical, 2)
    }

    /// Changes only the ticks: a rule with unsaved edits keeps them unsaved.
    private func tick(_ keys: [String], _ on: Bool) {
        var savedNow = saved
        var ruleTouched = false
        for k in keys where k.hasPrefix("s") {
            guard let i = Int(k.dropFirst()) else { continue }
            if rules.indices.contains(i) { rules[i].off = !on }
            if savedNow.indices.contains(i) { savedNow[i].off = !on; ruleTouched = true }
        }
        let ids = keys.filter { $0.hasPrefix("m") }.map { String($0.dropFirst()) }
        let wasManual = manual
        manual = manual.map { m in
            guard ids.contains(m["id"].string) else { return m }
            var o = m.object; o["off"] = .bool(!on); return .object(o)
        }
        let wasSaved = saved
        saved = savedNow
        let previous = saving
        saving = Task {
            await previous?.value
            do {
                if ruleTouched { try await Core.shared.call("SaveRules", ["playlists": .array(savedNow.map(\.json))]) }
                if !ids.isEmpty { try await Core.shared.call("ManualTick", JSON(ids), JSON(on)) }
                await model.refreshPendingPlaylists()
            } catch {
                for k in keys where k.hasPrefix("s") {
                    guard let i = Int(k.dropFirst()), wasSaved.indices.contains(i) else { continue }
                    if saved.indices.contains(i) { saved[i].off = wasSaved[i].off }
                    if rules.indices.contains(i) { rules[i].off = wasSaved[i].off }
                }
                let old = Dictionary(uniqueKeysWithValues: wasManual.map { ($0["id"].string, $0) })
                manual = manual.map { ids.contains($0["id"].string) ? (old[$0["id"].string] ?? $0) : $0 }
                model.show(error)
            }
        }
    }

    // MARK: The chosen one

    @ViewBuilder private var detail: some View {
        switch sel {
        case .rule(let i) where rules.indices.contains(i):
            RuleEditor(index: i, rules: $rules, saved: $saved, info: $info, fields: fields, hasDrive: hasDrive) { next in
                info = [:]
                sel = next.map { .rule($0) } ?? nil
                pickDefault()
                Task { await counts() }
            }
            .id(i)
        case .manual(let id):
            ManualEditor(id: id, changed: { Task { await refreshManual() } }, gone: {
                sel = nil
                Task { await refreshManual(); pickDefault() }
            })
            .id(id)
        case .songList:
            SongListPanel { _ in Task { await refreshManual(); await counts() } }
        case .importing:
            ImportPanel { id in Task { await refreshManual(); sel = .manual(id) } }
        default:
            NewPanel(hasDrive: hasDrive, byRule: {
                var n = 1, name = "New playlist"
                while rules.contains(where: { $0.name == name }) { n += 1; name = "New playlist \(n)" }
                rules.append(RuleDraft(name: name))
                sel = .rule(rules.count - 1)
            }, byHand: { id in Task { await refreshManual(); sel = .manual(id) } }, songList: { sel = .songList })
        }
    }
}

// MARK: - Model

struct ListInfo { var n: Int; var over: Bool; var tracks: [JSON] }

struct FieldSpec: Hashable {
    let name: String, ops: [String], numeric: Bool
    init(_ j: JSON) { name = j["name"].string; ops = j["ops"].strings; numeric = j["numeric"].bool }

    var label: String {
        switch name {
        case "added": "it was added"
        case "albumartist": "album artist"
        case "path": "folder or file"
        default: name.replacingOccurrences(of: "_", with: " ")
        }
    }

    func opLabel(_ op: String) -> String {
        if name == "year", let y = ["is": "is", "gte": "is from", "lte": "is up to"][op] { return y }
        return ["is": "is", "is_not": "is not", "contains": "contains", "not_contains": "does not contain", "within_days": "in the last"][op] ?? op
    }
}

struct RuleDraft: Equatable {
    struct Cond: Equatable { var field = "genre", op = "is", value = "" }
    var name = ""
    var any = false
    var conds: [Cond] = []
    var sort = "album"
    var limit = 0
    var off = false

    init(name: String) { self.name = name }
    init(_ j: JSON) {
        name = j["name"].string
        any = j["match"].string == "any"
        conds = j["conditions"].array.map { Cond(field: $0["field"].string, op: $0["op"].string, value: $0["value"].string) }
        sort = j["sort"].string.isEmpty ? "album" : j["sort"].string
        limit = j["limit"].int
        off = j["off"].bool
    }

    /// The file format (see examples/rules.json).
    var json: JSON {
        var o: [String: JSON] = [
            "name": .string(name.trimmingCharacters(in: .whitespaces)),
            "conditions": .array(conds.map { ["field": .string($0.field), "op": .string($0.op), "value": .string($0.value)] }),
        ]
        if any { o["match"] = "any" }
        if sort != "album" { o["sort"] = .string(sort) }
        if limit > 0 { o["limit"] = .number(Double(limit)) }
        if off { o["off"] = true }
        return .object(o)
    }
}

// MARK: - Covers

/// Up to four covers of a playlist's albums.
private struct Mosaic: View {
    let root: String
    let tracks: [JSON]
    var body: some View {
        var seen: [String: JSON] = [:], order: [String] = []
        for t in tracks {
            let dir = (t["path"].string as NSString).deletingLastPathComponent
            if seen[dir] == nil { seen[dir] = t; order.append(dir) }
            if order.count == 4 { break }
        }
        let picks = order.compactMap { seen[$0] }
        return Group {
            if picks.isEmpty {
                Image(systemName: "music.note.list").foregroundStyle(.secondary).frame(width: 36, height: 36).background(.quaternary)
            } else if picks.count < 4 {
                cover(picks[0]).frame(width: 36, height: 36)
            } else {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { cover(picks[0]); cover(picks[1]) }
                    GridRow { cover(picks[2]); cover(picks[3]) }
                }.frame(width: 36, height: 36)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func cover(_ t: JSON) -> some View {
        let path = t["path"].string
        return CoverView(key: "pl|" + root + "|" + (path as NSString).deletingLastPathComponent) {
            try await Core.shared.call("PlayerCover", JSON(root), JSON(path))
        }
    }
}

/// One track of the player: cover, title, artist and album, a play button.
private struct TrackLine: View {
    let root: String
    let track: JSON
    let play: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Button(action: play) { Image(systemName: "play.fill") }.buttonStyle(.borderless).help("Listen")
            CoverView(key: "pl|" + root + "|" + (track["path"].string as NSString).deletingLastPathComponent) {
                try await Core.shared.call("PlayerCover", JSON(root), track["path"])
            }
            .frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 3))
            VStack(alignment: .leading, spacing: 1) {
                Text(track["title"].string).lineLimit(1)
                Text([track["artist"].string.isEmpty ? track["albumArtist"].string : track["artist"].string, track["album"].string].filter { !$0.isEmpty }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if track["year"].int > 0 { Text(String(track["year"].int)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
        }
    }
}

private func previewItems(_ root: String, _ tracks: [JSON]) -> [Preview.Item] {
    tracks.map { Preview.Item(root: root, path: $0["path"].string, title: $0["title"].string, artist: $0["artist"].string) }
}

// MARK: - A rule

private struct RuleEditor: View {
    @Environment(AppModel.self) private var model
    let index: Int
    @Binding var rules: [RuleDraft]
    @Binding var saved: [RuleDraft]
    @Binding var info: [String: ListInfo]
    let fields: [FieldSpec]
    let hasDrive: Bool
    let reset: (Int?) -> Void

    @ViewState private var preview: JSON = .null
    @ViewState private var previewError: String?
    @ViewState private var status = ""
    @ViewState private var confirmDelete = false

    private static let sorts = [("album", "Album by album"), ("path", "By folder"), ("added", "Newest on the player first"), ("year", "Oldest first"), ("shuffle", "Shuffled")]

    private var rule: Binding<RuleDraft> { $rules[index] }
    private var dirty: Bool { !saved.indices.contains(index) || rules[index] != saved[index] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Name of the playlist", text: rule.name).textFieldStyle(.plain).font(.title2.weight(.semibold))
                Button("Delete", role: .destructive) { confirmDelete = true }
                Button("Revert") {
                    status = ""
                    if saved.indices.contains(index) { rules[index] = saved[index]; info["s\(index)"] = nil }
                    else { rules.remove(at: index); info = [:]; reset(rules.isEmpty ? nil : max(0, index - 1)) }
                }.disabled(!dirty)
                Button("Save") { save() }.buttonStyle(.borderedProminent).tint(.brandDeep).disabled(rules == saved)
                    .keyboardShortcut("s", modifiers: .command)
            }
            if dirty || !status.isEmpty { Text(dirty ? "Not saved yet." : status).font(.caption).foregroundStyle(.secondary) }

            ScrollView { sentence.frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 240).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button { rules[index].conds.append(.init()) } label: { Label("Add a condition", systemImage: "plus") }
                Picker("Order", selection: rule.sort) { ForEach(Self.sorts, id: \.0) { Text($0.1).tag($0.0) } }.fixedSize()
                HStack(spacing: 4) {
                    Text("At most")
                    TextField("no limit", value: Binding(get: { rules[index].limit == 0 ? nil : rules[index].limit }, set: { rules[index].limit = max(0, min(999, $0 ?? 0)) }), format: .number)
                        .frame(width: 70)
                    Text("songs")
                }
            }
            Divider()
            matches
        }
        .padding(20)
        .task(id: rules[index]) {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            await runPreview()
        }
        .confirmationDialog("Delete the playlist “\(rules[index].name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { delete() }
        } message: { Text("A copy already written to the player stays there.") }
    }

    /// The rule as a sentence: "Every song where genre is Jazz and year is from 1960".
    private var sentence: some View {
        let r = rules[index]
        return VStack(alignment: .leading, spacing: 8) {
            Text(r.conds.isEmpty ? "Every song on the player." : "Every song where")
            ForEach(r.conds.indices, id: \.self) { k in
                let c = r.conds[k]
                let spec = fields.first { $0.name == c.field } ?? fields.first ?? FieldSpec(["name": "genre", "ops": ["is"]])
                HStack(spacing: 6) {
                    if k > 0 {
                        Button(r.any ? "or" : "and") { rules[index].any.toggle() }
                            .help(r.any ? "Any of these is enough. Press to need all of them." : "All of these are needed. Press to accept any of them.")
                            .frame(width: 44)
                    } else {
                        Spacer().frame(width: 44)
                    }
                    Picker("", selection: Binding(get: { c.field }, set: { f in
                        rules[index].conds[k].field = f
                        if let s = fields.first(where: { $0.name == f }), !s.ops.contains(rules[index].conds[k].op) { rules[index].conds[k].op = s.ops.first ?? "is" }
                    })) { ForEach(fields, id: \.name) { Text($0.label).tag($0.name) } }
                        .labelsHidden().fixedSize()
                    if spec.ops.count > 1 {
                        Picker("", selection: $rules[index].conds[k].op) { ForEach(spec.ops, id: \.self) { Text(spec.opLabel($0)).tag($0) } }
                            .labelsHidden().fixedSize()
                    } else {
                        Text(spec.opLabel(c.op))
                    }
                    TextField(spec.numeric ? "0" : "type here", text: $rules[index].conds[k].value).frame(minWidth: 120, maxWidth: 260)
                    if c.field == "added" { Text("days") }
                    Button { rules[index].conds.remove(at: k) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove this condition")
                }
            }
        }
    }

    @ViewBuilder private var matches: some View {
        if !hasDrive {
            Note("Connect the player to see which songs match.")
            Spacer()
        } else if let previewError {
            ErrorText(message: previewError)
            Spacer()
        } else if preview.isNull {
            ProgressView(model.scanned.contains(model.root) ? "Looking for songs" : "Reading the player’s songs. This takes a minute the first time.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let p = preview
            let max = model.info["maxTracks"].int > 0 ? model.info["maxTracks"].int : 999
            let sample = p["sample"].array
            HStack {
                Text("\(Fmt.plural(p["kept"].int, "song")) \(p["kept"].int == 1 ? "matches" : "match")").font(.headline)
                if p["total"].int > p["kept"].int && !p["over"].bool {
                    Text("\(Fmt.count(p["total"].int)) match, the limit keeps \(Fmt.count(p["kept"].int)).").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !sample.isEmpty {
                    Button { Task { await playAll() } } label: { Label("Listen", systemImage: "play.circle") }
                }
            }
            if p["over"].bool {
                Label("The player holds \(max) songs in one playlist. Only the first \(max) in this order are written. Set a limit or add a condition to choose which ones.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.warn)
            }
            List(sample.indices, id: \.self) { k in
                TrackLine(root: model.root, track: sample[k]) { Preview.shared.play(previewItems(model.root, sample), at: k) }
            }
            .listStyle(.inset)
            if p["kept"].int > sample.count { Note("Showing the first \(sample.count).") }
        }
    }

    private func runPreview() async {
        guard hasDrive else { return }
        do {
            let r = try await Core.shared.call("PreviewRule", JSON(model.root), rules[index].json)
            if Task.isCancelled { return } // the rule changed meanwhile
            preview = r
            previewError = nil
            info["s\(index)"] = ListInfo(n: r["kept"].int, over: r["over"].bool, tracks: r["sample"].array)
            model.scanned.insert(model.root)
        } catch {
            previewError = error.localizedDescription
        }
    }

    private func playAll() async {
        guard let all = try? await Core.shared.call("RulePlaylist", JSON(model.root), rules[index].json).array, !all.isEmpty else { return }
        Preview.shared.play(previewItems(model.root, all), at: 0)
    }

    private func save() {
        let next = rules
        Task {
            do {
                try await Core.shared.call("SaveRules", ["playlists": .array(next.map(\.json))])
                saved = next
                status = "Saved."
                await model.refreshPendingPlaylists()
            } catch { model.show(error) }
        }
    }

    private func delete() {
        var nextRules = rules, nextSaved = saved
        nextRules.remove(at: index)
        if nextSaved.indices.contains(index) { nextSaved.remove(at: index) }
        Task {
            do {
                try await Core.shared.call("SaveRules", ["playlists": .array(nextSaved.map(\.json))])
                rules = nextRules
                saved = nextSaved
                reset(nextRules.isEmpty ? nil : max(0, index - 1))
                await model.refreshPendingPlaylists()
            } catch { model.show(error) }
        }
    }
}

// MARK: - By hand

private struct ManualEditor: View {
    @Environment(AppModel.self) private var model
    let id: String
    let changed: () -> Void
    let gone: () -> Void

    @ViewState private var view: JSON = .null
    @ViewState private var name = ""
    @ViewState private var adding = false
    @ViewState private var notice = ""
    @ViewState private var failure: String?
    @ViewState private var confirmDelete = false
    @ViewState private var acting = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if view.isNull {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                header
                HSplitView {
                    if adding {
                        LibraryPicker { paths in Task { await add(paths) } }
                            .frame(minWidth: 260, idealWidth: 320)
                    }
                    entries.frame(minWidth: 320)
                }
                if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
                ErrorText(message: failure)
            }
        }
        .padding(20)
        .task(id: id) {
            guard let v = await guarded({ try await Core.shared.call("ManualGet", JSON(model.root), JSON(id)) }) else { return }
            view = v
            name = v["name"].string
            if v["entries"].array.isEmpty { adding = true }
        }
        .confirmationDialog("Delete the playlist “\(view["name"].string)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                Task { if await guarded({ try await Core.shared.call("ManualDelete", JSON(id)) }) != nil { gone() } }
            }
        } message: { Text("A copy already written to the player stays there.") }
    }

    private var playable: [JSON] { view["entries"].array.filter { !$0["path"].string.isEmpty && !$0["missing"].bool } }

    private var header: some View {
        let n = view["count"].int, max = view["max"].int > 0 ? view["max"].int : 999
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name of the playlist", text: $name).textFieldStyle(.plain).font(.title2.weight(.semibold))
                    .focused($nameFocused)
                    .onSubmit { rename() }
                    .onChange(of: nameFocused) { _, f in if !f { rename() } }
                Button("Delete", role: .destructive) { confirmDelete = true }
                Button(adding ? "Done adding" : "Add songs") { adding.toggle() }
                    .buttonStyle(.borderedProminent).tint(adding ? .secondary : .brandDeep)
            }
            HStack {
                Text("\(n) of \(max) songs").font(.callout).foregroundStyle(n >= max ? Color.warn : .secondary)
                switch view["origin"].string {
                case "import": Text("· a copy of a playlist from the player").font(.callout).foregroundStyle(.secondary)
                case "taste": Text("· made from a song list").font(.callout).foregroundStyle(.secondary)
                case "navidrome": Text("· from Navidrome").font(.callout).foregroundStyle(.secondary)
                default: EmptyView()
                }
                Spacer()
                if !playable.isEmpty {
                    Button { Preview.shared.play(previewItems(model.root, playable), at: 0) } label: { Label("Listen", systemImage: "play.circle") }
                }
            }
            if view["unresolved"].int > 0 {
                Label("\(Fmt.plural(view["unresolved"].int, "line")) of the original could not be found on this storage. They stay in the list, marked, and are not written. Remove them when you have looked at them.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Color.warn)
            }
            if n >= max {
                Label("The player holds \(max) tracks per playlist. Remove some before adding more.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Color.warn)
            }
        }
    }

    private var entries: some View {
        let list = view["entries"].array
        return Group {
            if list.isEmpty {
                Text("Press + beside songs, albums or artists to add them.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(list.indices, id: \.self) { i in
                        let e = list[i]
                        HStack(spacing: 8) {
                            Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
                            if e["path"].string.isEmpty {
                                Text(e["raw"].string).lineLimit(1).help(e["raw"].string)
                                Text("Not found").font(.caption).foregroundStyle(Color.warn)
                            } else {
                                if !e["missing"].bool {
                                    Button {
                                        let p = playable
                                        Preview.shared.play(previewItems(model.root, p), at: p.firstIndex(of: e) ?? 0)
                                    } label: { Image(systemName: "play.fill") }.buttonStyle(.borderless)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e["title"].string).lineLimit(1)
                                    Text([e["artist"].string, e["album"].string].filter { !$0.isEmpty }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }.help(e["path"].string)
                                if e["missing"].bool { Text("Not on the player").font(.caption).foregroundStyle(Color.warn) }
                            }
                            Spacer()
                            Button { Task { await act({ try await Core.shared.call("ManualRemove", JSON(model.root), JSON(id), JSON(i)) }, "Removed. Saved.") } } label: {
                                Image(systemName: "xmark.circle.fill")
                            }.buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove from the playlist")
                        }
                    }
                    .onMove { from, to in
                        guard let f = from.first else { return }
                        let dest = to > f ? to - 1 : to
                        guard dest != f else { return }
                        Task { await act({ try await Core.shared.call("ManualMove", JSON(model.root), JSON(id), JSON(f), JSON(dest)) }, "Moved. Saved.") }
                    }
                }
                .listStyle(.inset)
                .overlay(alignment: .bottomTrailing) {
                    Text("Drag to reorder").font(.caption2).foregroundStyle(.tertiary).padding(6)
                }
            }
        }
    }

    private func guarded(_ fn: () async throws -> JSON) async -> JSON? {
        do { let v = try await fn(); failure = nil; return v } catch { failure = error.localizedDescription; return nil }
    }

    private func act(_ fn: () async throws -> JSON, _ ok: String) async {
        guard !acting else { return }
        acting = true
        defer { acting = false }
        if let v = await guarded(fn) { view = v; notice = ok; changed() }
    }

    private func add(_ paths: [String]) async {
        guard let r = await guarded({ try await Core.shared.call("ManualAdd", JSON(model.root), JSON(id), JSON(-1), JSON(paths)) }) else { return }
        view = r["view"]
        notice = Fmt.plural(r["added"].int, "song") + " added" + (r["dup"].int > 0 ? ", \(r["dup"].int) already in the playlist" : "") + ". Saved."
        changed()
    }

    private func rename() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != view["name"].string else { name = view["name"].string; return }
        Task {
            if let v = await guarded({ try await Core.shared.call("ManualRename", JSON(model.root), JSON(id), JSON(n)) }) {
                view = v
                notice = "Renamed. The next send writes it under the new name; the file with the old name stays on the player until you delete it."
                changed()
            } else { name = view["name"].string }
        }
    }
}

/// The player's songs as artist → album → song, each with a + to add.
private struct LibraryPicker: View {
    @Environment(AppModel.self) private var model
    let add: ([String]) -> Void
    @ViewState private var query = ""
    @ViewState private var artists: [JSON] = []
    @ViewState private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Find songs on the player", text: $query).textFieldStyle(.roundedBorder)
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if artists.isEmpty {
                Text(query.isEmpty ? "No music found." : "Nothing matches.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(artists, id: \.self) { a in
                        let albums = a["albums"].array
                        DisclosureGroup {
                            ForEach(albums, id: \.self) { al in
                                let tracks = al["tracks"].array
                                DisclosureGroup {
                                    ForEach(tracks.indices, id: \.self) { i in
                                        let t = tracks[i]
                                        HStack {
                                            Button { Preview.shared.play(previewItems(model.root, tracks), at: i) } label: { Image(systemName: "play.fill") }.buttonStyle(.borderless)
                                            Text(t["trackNo"].int > 0 ? "\(t["trackNo"].int)" : "").monospacedDigit().foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                                            Text(t["title"].string).lineLimit(1)
                                            Spacer()
                                            plus("Add \(t["title"].string)") { add([t["path"].string]) }
                                        }
                                    }
                                } label: {
                                    HStack {
                                        Text(al["name"].string).lineLimit(1)
                                        Text((al["year"].int > 0 ? "\(al["year"].int) · " : "") + "\(tracks.count)").font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        plus("Add the album \(al["name"].string)") { add(tracks.map { $0["path"].string }) }
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Text(a["name"].string).bold().lineLimit(1)
                                Text(Fmt.plural(a["trackCount"].int, "song")).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                plus("Add every song by \(a["name"].string)") { add(albums.flatMap { $0["tracks"].array.map { $0["path"].string } }) }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .task(id: query) {
            if loaded { try? await Task.sleep(for: .milliseconds(200)) }
            if Task.isCancelled { return }
            let found = (try? await Core.shared.call("Library", JSON(model.root), JSON(query)).array) ?? []
            if Task.isCancelled { return }
            artists = found
            loaded = true
        }
    }

    private func plus(_ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "plus.circle.fill") }.buttonStyle(.borderless).foregroundStyle(Color.brandDeep).help(help)
    }
}

// MARK: - New, import

private struct NewPanel: View {
    @Environment(AppModel.self) private var model
    let hasDrive: Bool
    let byRule: () -> Void
    let byHand: (String) -> Void
    let songList: () -> Void
    @ViewState private var asking = false
    @ViewState private var name = ""
    @ViewState private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How should it be filled?").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 14) {
                way("By a rule", "You describe the songs. It fills itself, and again each time you send.", "wand.and.stars", enabled: true, action: byRule)
                way("By hand", hasDrive ? "You pick the songs and their order from what is on the player." : "You pick the songs and their order. Connect the player first.", "hand.point.up.left", enabled: hasDrive) { asking = true }
                way("From a song list", "Paste a tracklist or a link to one of your Spotify playlists. It finds the songs you own.", "text.badge.plus", enabled: true, action: songList)
            }
            if asking {
                HStack {
                    TextField("Name of the playlist", text: $name).textFieldStyle(.roundedBorder).frame(maxWidth: 320).onSubmit { create() }
                    Button("Create") { create() }.buttonStyle(.borderedProminent).tint(.brandDeep).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            ErrorText(message: failure)
            Spacer()
        }
        .padding(20)
    }

    private func way(_ title: String, _ text: String, _ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.system(size: 26)).foregroundStyle(Color.brandDeep)
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .padding(14)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }

    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        Task {
            do {
                let v = try await Core.shared.call("ManualCreate", JSON(model.root), JSON(n))
                byHand(v["id"].string)
            } catch { failure = error.localizedDescription }
        }
    }
}

/// The player's own playlists; taking one makes a Songbindle copy.
private struct ImportPanel: View {
    @Environment(AppModel.self) private var model
    let done: (String) -> Void
    @ViewState private var failure: String?

    var body: some View {
        let found = (model.current?["playlists"].array ?? []).filter { !$0["owned"].bool }
        VStack(alignment: .leading, spacing: 10) {
            Text("Playlists on the player").font(.title2.weight(.semibold))
            Note("Copying one makes a Songbindle playlist you can edit. The original on the player is never changed.")
            ErrorText(message: failure)
            if found.isEmpty {
                Text("Songbindle made every playlist on this storage, or there are none.").foregroundStyle(.secondary).padding(.top, 10)
            } else {
                List(found, id: \.self) { p in
                    HStack {
                        Text(p["name"].string).help(p["rel"].string)
                        Text(Fmt.plural(p["tracks"].int, "line")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy it") {
                            Task {
                                do {
                                    let r = try await Core.shared.call("ManualImport", JSON(model.root), p["rel"])
                                    done(r["view"]["id"].string)
                                } catch { failure = error.localizedDescription }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            Spacer()
        }
        .padding(20)
        .task { await model.refreshStorages() }
    }
}
