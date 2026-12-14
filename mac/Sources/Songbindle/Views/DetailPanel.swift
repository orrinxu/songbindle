import SwiftUI

/// The right sidebar: details of the album or song chosen in Music.
struct DetailPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.inspect {
            case .album(let key):
                if let a = model.library.albums.first(where: { $0.key == key }) {
                    AlbumDetail(album: a)
                } else {
                    gone
                }
            case .macTrack(let rel):
                TrackInfoPanel(key: "pc|" + rel) { try await Core.shared.call("PcTrackInfo", JSON(rel)) } close: { model.inspect = nil }
                    .padding(10)
            case .playerTrack(let path):
                TrackInfoPanel(key: model.root + "|" + path) { try await Core.shared.call("PlayerTrackInfo", JSON(model.root), JSON(path)) } close: { model.inspect = nil }
                    .padding(10)
            case .navidromeAlbum(let id):
                NavidromeDetail(id: id, isAlbum: true)
            case .navidromePlaylist(let id):
                NavidromeDetail(id: id, isAlbum: false)
            case nil:
                gone
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .themed(\.panel)
    }

    private var gone: some View {
        ContentUnavailableView("Nothing selected", systemImage: "music.note", description: Text("Click an album or a song to see its details here."))
    }
}

/// An album: its cover, what it means for the player, and every song with a tick.
private struct AlbumDetail: View {
    @Environment(AppModel.self) private var model
    let album: PcAlbum

    var body: some View {
        let lib = model.library
        let c = lib.count(album.tracks)
        let formats = Array(Set(album.tracks.map { $0.format.uppercased() }.filter { !$0.isEmpty })).sorted().joined(separator: ", ")
        let bytes = album.tracks.reduce(Int64(0)) { $0 + $1.size }
        VStack(alignment: .leading, spacing: 10) {
            CoverView(key: "pc|" + album.tracks[0].rel, load: { try await Core.shared.call("PcCover", JSON(album.tracks[0].rel)) }, tints: true)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(album.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                Text(album.artist).foregroundStyle(.secondary)
                Text([album.year > 0 ? String(album.year) : "", Fmt.plural(album.tracks.count, "song"), Fmt.size(bytes), formats].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Text(c.stateText).font(.caption).foregroundStyle(c.send > 0 ? Color.brandDeep : .secondary)
            }
            HStack {
                Button(c.on < c.n ? "Add to bundle" : c.send > 0 ? "Take out of bundle" : "Untick album") { lib.toggle(album.tracks) }
                    .buttonStyle(.borderedProminent).tint(.brandDeep)
                Spacer()
                Button { model.inspect = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Close")
            }
            List(album.tracks) { t in
                HStack(spacing: 6) {
                    Toggle("", isOn: Binding(get: { lib.isTicked(t) }, set: { lib.set([t], on: $0) })).labelsHidden()
                    Text(t.trackNo > 0 ? String(t.trackNo) : "").monospacedDigit().foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                    Text(t.shownTitle).lineLimit(1)
                    Spacer()
                    if t.onPlayer { Image(systemName: "externaldrive.fill").font(.caption).foregroundStyle(Color.brandDeep).help("On the player") }
                }
                .help(t.rel)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.inspect = .macTrack(t.rel) }
            }
            .listStyle(.inset)
            Note("Double-click a song for its tags and picture.")
        }
        .padding(12)
    }
}
