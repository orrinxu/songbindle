import Foundation
import Observation
import SwiftUI

/// The places in the sidebar, in the order of the old window's menu, plus
/// Navidrome. "changes" (What will change) opens from the bundle panel.
enum Screen: String, CaseIterable, Identifiable, Hashable {
    case music, playlists, lyrics, navidrome, settings, changes
    var id: String { rawValue }

    static let sidebar: [Screen] = [.music, .playlists, .lyrics, .navidrome, .settings]

    var label: String {
        switch self {
        case .music: return "Music"
        case .playlists: return "Playlists"
        case .lyrics: return "Lyrics and covers"
        case .navidrome: return "Navidrome"
        case .settings: return "Settings"
        case .changes: return "What will change"
        }
    }

    var symbol: String {
        switch self {
        case .music: return "music.note"
        case .playlists: return "music.note.list"
        case .lyrics: return "text.bubble"
        case .navidrome: return "server.rack"
        case .settings: return "slider.horizontal.3"
        case .changes: return "arrow.left.arrow.right"
        }
    }
}

/// AppModel is what every screen shares: the engine's state that more than one
/// screen shows (storages, the chosen storage, settings), and navigation.
enum Inspect: Hashable { case album(String), macTrack(String), playerTrack(String), navidromeAlbum(String), navidromePlaylist(String) }

/// What the Navidrome server offers, and what is on the download list.
/// Shared so the right sidebar can add to and take from the list.
@MainActor
@Observable
final class NavidromeState {
    var catalog: JSON = .null
    var albums: Set<String> = []
    var playlists: Set<String> = []
    func album(_ id: String) -> JSON? { catalog["albums"].array.first { $0["id"].string == id } }
    func playlist(_ id: String) -> JSON? { catalog["playlists"].array.first { $0["id"].string == id } }
    func toggleAlbum(_ id: String) { if albums.contains(id) { albums.remove(id) } else { albums.insert(id) } }
    func togglePlaylist(_ id: String) { if playlists.contains(id) { playlists.remove(id) } else { playlists.insert(id) } }
}

@MainActor
@Observable
final class AppModel {
    var screen: Screen = .music
    var storages: [JSON] = []
    /// The chosen storage's root. Remembered between launches.
    var root: String = UserDefaults.standard.string(forKey: "root") ?? "" {
        didSet { if rememberRoot && !root.isEmpty { UserDefaults.standard.set(root, forKey: "root") } }
    }
    /// Off while the app picks a storage by itself, so your own choice is kept.
    @ObservationIgnored private var rememberRoot = true
    var settings: JSON = .null
    var info: JSON = .null
    var ready = false
    var fatal: String?
    /// Bumped whenever the player's contents or the selection change, so screens reload.
    var generation = 0
    /// A short message shown at the bottom of the window.
    var toast: String?
    /// What the right sidebar shows details of; nil hides it.
    var inspect: Inspect?
    /// The Send popover in the toolbar.
    var showSend = false

    /// The music on this Mac with the ticks (Music screen and bundle panel).
    let library = Library()
    let navidrome = NavidromeState()
    /// Storage roots whose tags were read in this session (playlists can be checked then).
    var scanned: Set<String> = []
    /// Playlists the next send would write or update on the chosen storage.
    var pendingPlaylists: [JSON] = []
    var pendingFor = ""
    /// A Language Study plan to review on the What will change screen (nil: a normal sync review).
    var studyPlan: JSON?
    /// How the last send from the bundle ended when it needs the review screen (stopped, failed).
    var syncOutcome: JSON?

    /// Asks what the next playlist write would do. Only once the player's tags
    /// were read, because that can take a minute.
    func refreshPendingPlaylists() async {
        let r = root
        guard !r.isEmpty, scanned.contains(r) else { pendingPlaylists = []; return }
        if let p = try? await Core.shared.call("ReviewPlan", JSON(r)), r == root {
            pendingPlaylists = p["items"].array.filter { ["new", "updated"].contains($0["status"].string) }
                + p["retire"].array.map { r in var o = r.object; o["status"] = "retire"; return .object(o) }
            pendingFor = r
        }
    }

    var current: JSON? { storages.first { $0["root"].string == root } }

    static func storageName(_ s: JSON) -> String {
        switch s["kind"].string {
        case "internal": return "Internal memory"
        case "microsd": return "microSD card"
        default: return s["label"].string.isEmpty ? s["root"].string : s["label"].string
        }
    }

    func start() async {
        Core.shared.start()
        do {
            try await Core.shared.ready()
            info = try await Core.shared.call("Info")
            settings = try await Core.shared.call("Settings")
            await refreshStorages()
            ready = true
        } catch {
            fatal = error.localizedDescription
        }
    }

    func refreshStorages() async {
        do {
            let list = try await Core.shared.call("Storages")
            storages = list.array
            if current == nil {
                // Back to the storage you chose last, else the microSD card, else the first one.
                let wanted = UserDefaults.standard.string(forKey: "root") ?? ""
                let pick = storages.first { $0["root"].string == wanted }
                    ?? storages.first { $0["kind"].string == "microsd" }
                    ?? storages.first
                rememberRoot = pick?["root"].string == wanted
                root = pick?["root"].string ?? ""
                rememberRoot = true
            }
        } catch {
            show(error)
        }
    }

    func reloadSettings() async {
        if let s = try? await Core.shared.call("Settings") { settings = s }
    }

    func changed() { generation += 1 }

    /// Ejects one storage (the microSD card and the internal memory are separate drives).
    func eject(_ storage: JSON) {
        let url = URL(fileURLWithPath: storage["root"].string)
        let name = AppModel.storageName(storage)
        Task {
            Preview.shared.close()
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                show("\(name) was ejected.")
                await refreshStorages()
            } catch {
                show("Could not eject \(name): \(error.localizedDescription). Close anything that uses it and try again.")
            }
        }
    }

    func show(_ error: Error) { toast = error.localizedDescription }
    func show(_ message: String) { toast = message }
}

// MARK: - Formatting shared by the screens

enum Fmt {
    static func count(_ n: Int) -> String { n.formatted(.number) }
    static func plural(_ n: Int, _ word: String, _ plural: String? = nil) -> String {
        "\(count(n)) \(n == 1 ? word : (plural ?? word + "s"))"
    }
    /// Like the old window: GB with one decimal, MB below 1 GB.
    static func bytes(_ n: Int64) -> String {
        if n <= 0 { return "0 GB" }
        let gb = Double(n) / 1e9
        if gb >= 100 { return "\(Int(gb.rounded())) GB" }
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return "\(Int((Double(n) / 1e6).rounded())) MB"
    }
    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
