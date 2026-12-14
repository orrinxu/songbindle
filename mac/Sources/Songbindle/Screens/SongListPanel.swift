import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// What "From a song list" holds while you move around the app.
@MainActor
@Observable
final class SongListState {
    static let shared = SongListState()
    var seeds: [JSON] = []
    var stats: [String: JSON] = [:]
    var engine = "offline"
    var useTags = false
    var proposals: [JSON]?
    var picked: Set<Int> = []
    var nextID = 1
    var paste = ""
    var notice = ""
    var bad = false
    var wrote: (text: String, bad: Bool)?
}

/// "From a song list": pasted tracklists, Spotify playlist links or CSV exports
/// are matched against the music on the player, and become playlists of the
/// songs you own. Offline sends nothing anywhere; no AI model is used.
struct SongListPanel: View {
    @Environment(AppModel.self) private var model
    let saved: ([String]) -> Void
    @Bindable private var T = SongListState.shared
    @ViewState private var busy = false

    private static let kindLabel = ["list": "Pasted list", "spotify": "Spotify playlist", "exportify": "Exportify CSV", "ytmusic": "YT Music Takeout", "csv": "CSV"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("From a song list").font(.title2.weight(.semibold))
            Picker("Matching", selection: $T.engine) {
                Text("Offline: songs and artists you own").tag("offline")
                Text("Last.fm similar artists").tag("lastfm")
            }
            .pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            .onChange(of: T.engine) { _, _ in T.proposals = nil }
            Note(T.engine == "lastfm"
                 ? "Only artist names are sent to Last.fm, with your own key. Titles, files and playlists stay on this Mac. Last.fm’s terms reserve similar-artist data for Pro subscribers."
                 : "Nothing leaves this Mac. With Spotify connected in Settings, a playlist link asks Spotify for that playlist only. No AI model is used.")

            HSplitView {
                seedsColumn.frame(minWidth: 300, idealWidth: 360)
                suggestions.frame(minWidth: 340)
            }
        }
        .padding(20)
        .task(id: model.root) { await refreshStats() }
    }

    // MARK: Your lists

    private var seedsColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Songs you like").font(.headline)
            TextEditor(text: $T.paste)
                .font(.callout.monospaced())
                .frame(minHeight: 90, maxHeight: 140)
                .overlay(alignment: .topLeading) {
                    if T.paste.isEmpty {
                        Text("A link to one of your Spotify playlists, or\nArtist - Title, one per line\nBjörk - Hyperballad")
                            .font(.callout.monospaced()).foregroundStyle(.tertiary).padding(6).allowsHitTesting(false)
                    }
                }
                .border(.quaternary)
            HStack {
                Button("Add list") { Task { await addText() } }.disabled(busy)
                Button("Import a CSV…") { importCSV() }.disabled(busy)
                if busy { ProgressView().controlSize(.small) }
            }
            if !T.notice.isEmpty { Text(T.notice).font(.caption).foregroundStyle(T.bad ? Color.warn : .secondary) }
            Note("Plain list: Artist - Title per line. CSV: an Exportify export, or the “music library songs” file from Google Takeout for YouTube Music. Spotify links work for your own playlists once Spotify is connected in Settings.")
            Text("Your lists").font(.headline).padding(.top, 4)
            if T.seeds.isEmpty {
                Text("No lists yet.").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(T.seeds, id: \.self) { s in seedCard(s) }
                }
            }
        }
        .padding(.trailing, 8)
    }

    private func seedCard(_ s: JSON) -> some View {
        let id = s["id"].string
        let st = T.stats[id]
        let total = st?["total"].int ?? s["tracks"].array.count
        let matched = st?["matched"].int ?? 0
        let missing = st?["missing"].array ?? []
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(s["name"].string).bold().lineLimit(1)
                Spacer()
                Text(Self.kindLabel[s["kind"].string] ?? s["kind"].string).font(.caption).foregroundStyle(.secondary)
                Button { T.seeds.removeAll { $0["id"].string == id }; T.proposals = nil; Task { await refreshStats() } } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            Text("\(Fmt.plural(s["tracks"].array.count, "track")) · on your player: \(matched) of \(total)").font(.caption).foregroundStyle(.secondary)
            ProgressView(value: total > 0 ? Double(matched) / Double(total) : 0).tint(.brand)
            HStack {
                if !missing.isEmpty { Button("Copy the missing songs") { copyMissing(missing) } }
                if let link = s["link"].stringOrNil, let url = URL(string: link) { Button("Open in Spotify") { NSWorkspace.shared.open(url) } }
                if s["kind"].string == "spotify" { Spacer(); Text("Songs supplied by Spotify").font(.caption2).foregroundStyle(.secondary) }
            }.controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Playlists it can make

    private var suggestions: some View {
        let props = T.proposals ?? []
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Playlists it can make").font(.headline)
                Spacer()
                if T.engine == "lastfm" { Toggle("Add Last.fm tags to the reason", isOn: $T.useTags).controlSize(.small) }
                Button(T.engine == "lastfm" ? "Ask Last.fm and build" : "Build from what I own") { Task { await build() } }
                    .buttonStyle(.borderedProminent).tint(.brandDeep).disabled(T.seeds.isEmpty || busy || !model.settings.isNull && T.engine == "lastfm" && !model.settings["lastfmKeySet"].bool)
            }
            if T.engine == "lastfm" && !model.settings["lastfmKeySet"].bool {
                HStack { Label("The Last.fm engine needs your own API key.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.warn); Button("Open Settings") { model.screen = .settings } }
            }
            if let w = T.wrote { Text(w.text).font(.callout).foregroundStyle(w.bad ? Color.warn : .secondary) }
            if T.proposals != nil && props.isEmpty {
                Text("Nothing could be built: none of the songs or similar artists are on this storage.").foregroundStyle(.secondary)
            }
            if props.count > 1 {
                HStack {
                    Text("\(T.picked.count) of \(Fmt.plural(props.count, "playlist")) ticked").font(.caption).foregroundStyle(.secondary)
                    Button("Tick all") { T.picked = Set(props.indices) }.disabled(T.picked.count == props.count)
                    Button("Untick all") { T.picked = [] }.disabled(T.picked.isEmpty)
                }.controlSize(.small)
            }
            ScrollView {
                VStack(spacing: 10) { ForEach(props.indices, id: \.self) { i in proposalCard(props[i], i) } }
            }
            if !props.isEmpty {
                Note("Nothing is written until you press a button below. Only ticked playlists are used, and a playlist Songbindle did not make is never replaced.")
                HStack {
                    Spacer()
                    Button("Keep as playlists") { Task { await keep() } }
                        .help("Saves them with your other playlists; they go to the player with the next Send")
                        .disabled(T.picked.isEmpty || busy)
                    Button(T.picked.count > 1 ? "Write \(T.picked.count) to the player now" : "Write to the player now") { Task { await writeNow() } }
                        .buttonStyle(.borderedProminent).tint(.brandDeep).disabled(T.picked.isEmpty || busy || model.current == nil)
                }
            }
        }
        .padding(.leading, 8)
    }

    private func proposalCard(_ p: JSON, _ i: Int) -> some View {
        let tracks = p["tracks"].array, missing = p["missing"].array
        let shown = Array(tracks.prefix(5))
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("", isOn: Binding(get: { T.picked.contains(i) }, set: { if $0 { T.picked.insert(i) } else { T.picked.remove(i) } }))
                    .toggleStyle(.checkbox).labelsHidden()
                Text(p["name"].string).font(.headline)
                Spacer()
                Text(Fmt.plural(p["total"].int, "track")).font(.caption).foregroundStyle(.secondary)
            }
            Text(p["because"].string).font(.caption).foregroundStyle(.secondary)
            ForEach(shown.indices, id: \.self) { j in
                HStack(spacing: 6) {
                    Button { Preview.shared.play(items(tracks), at: j) } label: { Image(systemName: "play.fill") }.buttonStyle(.borderless)
                    Text(shown[j]["title"].string).lineLimit(1)
                    Text(shown[j]["artist"].string).foregroundStyle(.secondary).lineLimit(1)
                }.font(.callout)
            }
            ForEach(missing.prefix(3).indices, id: \.self) { j in
                HStack(spacing: 6) {
                    Image(systemName: "minus.circle").foregroundStyle(.tertiary)
                    Text(missing[j]["title"].string).lineLimit(1)
                    Text(missing[j]["artist"].string).lineLimit(1)
                    Text("not on your player").font(.caption2)
                }.font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Text((p["total"].int > shown.count ? "+ \(p["total"].int - shown.count) more" : "") + (missing.isEmpty ? "" : " · \(missing.count) not on your player"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { Preview.shared.play(items(tracks), at: 0) } label: { Label("Listen", systemImage: "play.circle") }
                if !missing.isEmpty { Button("Copy the missing songs") { copyMissing(missing) } }
            }.controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Actions

    private func items(_ tracks: [JSON]) -> [Preview.Item] {
        tracks.map { Preview.Item(root: model.root, path: $0["path"].string, title: $0["title"].string, artist: $0["artist"].string) }
    }

    private func say(_ t: String, bad: Bool = false) { T.notice = t; T.bad = bad }

    private func copyMissing(_ list: [JSON]) {
        let text = list.map { ($0["artist"].string.isEmpty ? "" : $0["artist"].string + " - ") + $0["title"].string }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        say("Copied \(Fmt.plural(list.count, "missing song")).")
    }

    private func addParsed(_ p: JSON) async {
        if !p["message"].string.isEmpty { say(p["message"].string, bad: p["seed"].isNull) }
        guard !p["seed"].isNull else { return }
        var seed = p["seed"].object
        seed["id"] = .string("s\(T.nextID)")
        T.nextID += 1
        T.seeds.append(.object(seed))
        T.proposals = nil
        await refreshStats()
    }

    private func addText() async {
        let txt = T.paste
        guard !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { say("Paste a list first.", bad: true); return }
        busy = true
        defer { busy = false }
        guard let p = try? await Core.shared.call("TasteParseText", JSON("Pasted list \(T.seeds.count + 1)"), JSON(txt)) else { return }
        if !p["playlists"].array.isEmpty && model.settings["spotifyConnected"].bool {
            await addSpotify(p)
            return
        }
        if !p["playlists"].array.isEmpty { say("Connect Spotify in Settings to read playlist links.", bad: p["seed"].isNull) }
        await addParsed(p)
        if !p["seed"].isNull { T.paste = "" }
    }

    /// Reads the linked Spotify playlists one after the other; links that fail stay in the box.
    private func addSpotify(_ p: JSON) async {
        var notes: [String] = [], failed: [String] = [], left: [String] = []
        if !p["seed"].isNull { await addParsed(["seed": p["seed"]]) }
        for id in p["playlists"].strings {
            say("Reading the playlist from Spotify…")
            do {
                let r = try await Core.shared.call("TasteSpotify", JSON(id))
                await addParsed(["seed": r["seed"]])
                notes.append(!r["message"].string.isEmpty ? r["message"].string : "Read “\(r["seed"]["name"].string)”: \(Fmt.plural(r["seed"]["tracks"].array.count, "song")).")
            } catch {
                failed.append(error.localizedDescription)
                left.append("https://open.spotify.com/playlist/" + id)
            }
        }
        if p["otherLinks"].bool { failed.append("Some links were not playlist links and were skipped.") }
        T.paste = left.joined(separator: "\n")
        if !failed.isEmpty { await model.reloadSettings() }
        say((failed + notes).joined(separator: " "), bad: !failed.isEmpty)
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        Task {
            do {
                let p = try await Core.shared.call("TasteParseCSV", JSON(url.deletingPathExtension().lastPathComponent), JSON(text))
                await addParsed(p)
            } catch { say(error.localizedDescription, bad: true) }
        }
    }

    private func refreshStats() async {
        T.stats = [:]
        guard !T.seeds.isEmpty, model.current != nil else { return }
        do {
            let st = try await Core.shared.call("TasteStats", JSON(model.root), .array(T.seeds))
            for s in st.array { T.stats[s["id"].string] = s }
        } catch { say(error.localizedDescription, bad: true) }
    }

    private func build() async {
        busy = true
        defer { busy = false }
        say(T.engine == "lastfm" ? "Asking Last.fm about your artists (answers are remembered; about five requests a second)…" : "Matching…")
        do {
            let r = try await Core.shared.call("TasteSuggest", JSON(model.root), .array(T.seeds), JSON(T.engine), JSON(T.useTags))
            let props = r["proposals"].array
            T.wrote = nil
            T.proposals = props
            T.picked = Set(props.indices)
            say("\(Fmt.plural(props.count, "playlist")) built" + (r["engine"].string == "lastfm" ? " (\(Fmt.plural(r["requests"].int, "Last.fm request")))" : " without leaving this Mac") + ".")
        } catch { say(error.localizedDescription, bad: true) }
    }

    private var chosen: JSON {
        let props = T.proposals ?? []
        return .array(T.picked.sorted().filter { props.indices.contains($0) }.map { i in
            ["name": props[i]["name"], "paths": .array(props[i]["tracks"].array.map { $0["path"] })]
        })
    }

    private func keep() async {
        busy = true
        defer { busy = false }
        do {
            let names = try await Core.shared.call("TasteSend", JSON(model.root), chosen)
            T.wrote = ("Kept as playlists: \(names.strings.map { "“\($0)”" }.joined(separator: ", ")). They go to the player with the next Send.", false)
            await model.refreshPendingPlaylists()
            saved(names.strings)
        } catch { T.wrote = (error.localizedDescription, true) }
    }

    private func writeNow() async {
        busy = true
        defer { busy = false }
        let q: (JSON) -> String = { $0.strings.map { "“\($0)”" }.joined(separator: ", ") }
        do {
            let r = try await Core.shared.call("TasteWrite", JSON(model.root), chosen)
            var parts: [String] = []
            if !r["written"].array.isEmpty { parts.append("Written to the player: \(q(r["written"])).") }
            if !r["replaced"].array.isEmpty { parts.append("Replaced its earlier version: \(q(r["replaced"])).") }
            if !r["same"].array.isEmpty { parts.append("Already on the player: \(q(r["same"])).") }
            if !r["refused"].array.isEmpty { parts.append("Not written: \(q(r["refused"])). The player already has a playlist with that name that Songbindle did not make. Rename yours first.") }
            if r["written"].array.count + r["replaced"].array.count > 0 { parts.append("Eject the player and let it rebuild its database.") }
            T.wrote = (parts.joined(separator: " "), !r["refused"].array.isEmpty)
            await model.refreshPendingPlaylists()
            await model.refreshStorages()
            saved([])
        } catch { T.wrote = (error.localizedDescription, true) }
    }
}
