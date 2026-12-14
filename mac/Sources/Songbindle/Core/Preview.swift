import AVFoundation
import Observation
import SwiftUI

/// Preview plays songs that are on the player, through the engine's local
/// audio server (MediaURL), like the old window's preview player.
@MainActor
@Observable
final class Preview {
    static let shared = Preview()

    struct Item: Hashable {
        let root: String
        let path: String
        let title: String
        let artist: String
    }

    private(set) var queue: [Item] = []
    private(set) var index = 0
    private(set) var playing = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    var current: Item? { queue.indices.contains(index) ? queue[index] : nil }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    func play(_ items: [Item], at i: Int) {
        queue = items
        index = i
        start()
    }

    private var seq = 0

    private func start() {
        guard let item = current else { return }
        seq += 1
        let my = seq
        Task {
            do {
                let path = try await Core.shared.call("MediaURL", JSON(item.root), JSON(item.path)).string
                guard my == seq else { return } // a newer song was asked for meanwhile
                guard let url = Core.shared.mediaURL(path) else { return }
                stopPlayer()
                let p = AVPlayer(url: url)
                player = p
                timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 10), queue: .main) { [weak self] t in
                    MainActor.assumeIsolated {
                        self?.position = t.seconds
                        if let d = p.currentItem?.duration.seconds, d.isFinite { self?.duration = d }
                    }
                }
                endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.next() }
                }
                p.play()
                playing = true
            } catch {
                guard my == seq else { return }
                stopPlayer()
                playing = false
            }
        }
    }

    func toggle() {
        guard let player else { return }
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }

    func next() {
        if index + 1 < queue.count { index += 1; start() } else { playing = false }
    }

    func previous() {
        if position > 3 { seek(0); return }
        if index > 0 { index -= 1; start() }
    }

    func seek(_ seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        position = seconds
    }

    func close() {
        stopPlayer()
        queue = []
        playing = false
    }

    private func stopPlayer() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player = nil
        position = 0
        duration = 0
    }
}

/// The bar at the bottom of the window while something plays.
struct PreviewBar: View {
    private var preview: Preview { Preview.shared }
    var body: some View {
        if let item = preview.current {
            HStack(spacing: 12) {
                Button { preview.previous() } label: { Image(systemName: "backward.fill") }
                Button { preview.toggle() } label: { Image(systemName: preview.playing ? "pause.fill" : "play.fill").font(.title3) }
                Button { preview.next() } label: { Image(systemName: "forward.fill") }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.callout.weight(.medium)).lineLimit(1)
                    Text(item.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.frame(width: 200, alignment: .leading)
                Text(Fmt.duration(Int(preview.position))).monospacedDigit().font(.caption)
                Slider(value: Binding(get: { preview.position }, set: { preview.seek($0) }), in: 0...max(1, preview.duration))
                Text(Fmt.duration(Int(preview.duration))).monospacedDigit().font(.caption)
                Button { preview.close() } label: { Image(systemName: "xmark") }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.bar)
        }
    }
}
