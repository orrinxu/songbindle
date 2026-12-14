import Foundation
import Observation

/// One track in the music folders on this Mac (the engine's pcRow).
struct PcTrack: Decodable, Identifiable, Hashable {
    let rel: String
    let lib: Int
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
    let onPlayer: Bool
    let selected: Bool

    var id: String { rel }
    var key: String { rel.lowercased() }
    /// The artist an album is filed under, and the album name, with stand-ins for missing tags.
    var shownArtist: String { !albumArtist.isEmpty ? albumArtist : !artist.isEmpty ? artist : "(unknown artist)" }
    var shownAlbum: String { album.isEmpty ? "(unknown album)" : album }
    var shownTitle: String { title.isEmpty ? (rel as NSString).lastPathComponent : title }
}

/// An album as the Music screen groups it: by album artist and name, or, with
/// no album artist, by folder (so a compilation stays one album).
struct PcAlbum: Identifiable, Hashable {
    let key: String
    var name: String
    var artist: String
    var year: Int
    var tracks: [PcTrack]
    var search: String = ""
    var id: String { key }
}

/// What a set of tracks means for the player: on = ticked, have = there
/// already, send = ticked and not there yet (bytes: their size).
struct TickCount {
    var n = 0, on = 0, have = 0, send = 0
    var bytes: Int64 = 0

    var stateText: String {
        if send > 0 { return send == n ? "In the bundle" : "\(send) of \(n) in the bundle" }
        if have > 0 && on < have { return on > 0 ? "On the player, some unticked" : "On the player, unticked" }
        if have > 0 { return have == n ? "On the player" : "\(have) of \(n) on the player" }
        return "Not on the player"
    }
}

/// Library is the music on this Mac with the ticks ("goes to the player"),
/// shared by the Music screen and the bundle panel. Ticks are saved as the
/// selection Sync uses, half a second after the last change.
@MainActor
@Observable
final class Library {
    private(set) var tracks: [PcTrack] = []
    private(set) var albums: [PcAlbum] = []
    var selected: Set<String> = []
    private(set) var stale: [String] = []
    private(set) var key: String?
    private(set) var loading = false
    /// Showing the list from last time while the real one is read.
    private(set) var refreshing = false
    private var edits = 0
    /// Set by drop(): the next load reads the folders again, while the list stays on screen.
    private var needsReload = false
    /// The storage the tracks in memory belong to.
    private var heldRoot: String?
    /// Ticks changed while the list was being read, applied on top of the saved selection afterwards.
    private var pendingOn: Set<String> = []
    private var pendingOff: Set<String> = []
    var error: String?
    private(set) var seeded = false
    private(set) var noSelection = false
    private(set) var problems = 0
    var saveText = ""

    private var saveTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?

    var isLoaded: Bool { key != nil }

    func isTicked(_ t: PcTrack) -> Bool { selected.contains(t.key) }

    func count(_ rows: [PcTrack]) -> TickCount {
        var c = TickCount()
        for r in rows {
            let t = selected.contains(r.key)
            c.n += 1
            if t { c.on += 1 }
            if r.onPlayer { c.have += 1 }
            if t && !r.onPlayer { c.send += 1; c.bytes += r.size }
        }
        return c
    }

    /// Reads the library for the storage at root ("" with no player). Later
    /// calls for the same storage reuse it unless rescan is set.
    func load(root: String, rescan: Bool = false) async {
        if !rescan, key == root, !needsReload { return }
        if let loadTask, !rescan { await loadTask.value; if key == root && !needsReload { return } }
        // Ticks waiting to be saved are saved before anything replaces them.
        _ = await flush()
        // The list from last time, shown at once while the real one is read.
        // Its ticks are only for show: the saved selection read below decides.
        if heldRoot != root, let snap = await Self.readSnapshot(root), heldRoot != root {
            try? apply(snap)
            key = root
            heldRoot = root
        }
        refreshing = key == root
        pendingOn = []
        pendingOff = []
        let job = Task { @MainActor in
            loading = true
            defer { loading = false; refreshing = false }
            do {
                let d = try await Core.shared.call("PcLibrary", JSON(root), JSON(rescan))
                try apply(d)
                key = root
                heldRoot = root
                needsReload = false
                error = nil
                Self.writeSnapshot(root, d)
                if !pendingOn.isEmpty || !pendingOff.isEmpty {
                    let have = Set(tracks.map(\.key))
                    selected.formUnion(pendingOn.intersection(have))
                    selected.subtract(pendingOff)
                    pendingOn = []
                    pendingOff = []
                    loading = false
                    changed()
                }
            } catch {
                self.error = error.localizedDescription
                key = nil
                heldRoot = nil
            }
        }
        loadTask = job
        await job.value
    }

    /// Shows a PcLibrary answer, with the selection it carries.
    private func apply(_ d: JSON) throws {
        let rows: [PcTrack] = try d["tracks"].decode()
        tracks = rows
        selected = Set(rows.filter(\.selected).map(\.key))
        stale = d["stale"].strings
        seeded = d["seeded"].bool
        noSelection = d["noSelection"].bool
        problems = d["problems"].int
        albums = Self.group(rows)
    }

    // MARK: The list from last time (song names and tags only, never audio)

    private static func snapshotURL(_ root: String) -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let name = root.isEmpty ? "no-player" : root.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return base.appendingPathComponent("Songbindle", isDirectory: true).appendingPathComponent("library-\(name).json")
    }

    private static func readSnapshot(_ root: String) async -> JSON? {
        guard let url = snapshotURL(root) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(JSON.self, from: data)
        }.value
    }

    private static func writeSnapshot(_ root: String, _ d: JSON) {
        guard let url = snapshotURL(root) else { return }
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(d) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Forget the library so the next load reads it again (after a send, a delete, a folder change).
    func drop() { needsReload = true }

    func set(_ rows: [PcTrack], on: Bool) {
        for r in rows {
            if on { selected.insert(r.key) } else { selected.remove(r.key) }
            if loading {
                if on { pendingOn.insert(r.key); pendingOff.remove(r.key) } else { pendingOff.insert(r.key); pendingOn.remove(r.key) }
            }
        }
        changed()
    }

    /// The + / tick on an album or artist: add all when some are unticked, else take all out.
    func toggle(_ rows: [PcTrack]) {
        let c = count(rows)
        set(rows, on: c.on < c.n)
    }

    private func changed() {
        edits += 1
        // While the list is being read the ticks on screen may be last time's:
        // changes are kept aside and saved once the real selection is in.
        if loading { saveText = "Saved when your music has been read"; return }
        saveText = "Saving…"
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            _ = await save()
        }
    }

    @discardableResult
    private func save() async -> Bool {
        saveTask = nil
        let paths = tracks.filter { selected.contains($0.key) }.map(\.rel) + stale
        do {
            try await Core.shared.call("PcSaveSelection", JSON(paths))
            saveText = "Selection saved"
            return true
        } catch {
            saveText = "Not saved: " + error.localizedDescription
            return false
        }
    }

    /// Saves now when a change is still waiting. False: it could not be saved.
    func flush() async -> Bool {
        guard let t = saveTask else { return true }
        t.cancel()
        return await save()
    }

    static func group(_ rows: [PcTrack]) -> [PcAlbum] {
        var byKey: [String: PcAlbum] = [:]
        var order: [String] = []
        for r in rows {
            let dir = r.key.range(of: "/", options: .backwards).map { String(r.key[..<$0.upperBound]) } ?? ""
            let key = r.shownAlbum.lowercased() + "|" + (r.albumArtist.isEmpty ? "/" + dir : r.albumArtist.lowercased())
            if byKey[key] == nil {
                byKey[key] = PcAlbum(key: key, name: r.shownAlbum, artist: r.shownArtist, year: 0, tracks: [])
                order.append(key)
            }
            if r.albumArtist.isEmpty, byKey[key]!.artist != r.shownArtist { byKey[key]!.artist = "Various artists" }
            if r.year > 0, byKey[key]!.year == 0 { byKey[key]!.year = r.year }
            byKey[key]!.tracks.append(r)
        }
        var list = order.map { byKey[$0]! }
        for i in list.indices {
            list[i].tracks.sort { ($0.discNo, $0.trackNo, $0.key) < ($1.discNo, $1.trackNo, $1.key) }
            let a = list[i]
            list[i].search = ([a.name, a.artist, String(a.year)] + a.tracks.map { $0.title + " " + $0.artist + " " + $0.genre }).joined(separator: " ").lowercased()
        }
        return list.sorted {
            let (x, y) = ($0.artist.lowercased(), $1.artist.lowercased())
            if x != y { return x < y }
            if $0.year != $1.year { return $0.year < $1.year }
            return $0.name.lowercased() < $1.name.lowercased()
        }
    }
}

extension Fmt {
    /// Sizes as the old window wrote them in lists: B, KB, MB, GB.
    static func size(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: d >= 1e10 ? "%.0f GB" : "%.1f GB", d / 1e9) }
        if d >= 1e6 { return "\(Int((d / 1e6).rounded())) MB" }
        if d >= 1e3 { return "\(Int((d / 1e3).rounded())) KB" }
        return "\(n) B"
    }
}
