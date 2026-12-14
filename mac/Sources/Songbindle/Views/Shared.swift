import AppKit
import SwiftUI

/// Brand colours from the old window and icon.
extension Color {
    static let brand = Color(red: 0x4f / 255, green: 0xc7 / 255, blue: 0x9a / 255)
    static let brandDeep = Color(red: 0x14 / 255, green: 0x63 / 255, blue: 0x50 / 255)
    static let warn = Color(red: 0xc8 / 255, green: 0x45 / 255, blue: 0x2a / 255)
}

/// A red line with an engine error, or nothing.
struct ErrorText: View {
    let message: String?
    var body: some View {
        if let message, !message.isEmpty {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.warn)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A grey explanatory line.
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A screen's title row with an optional trailing control area.
struct ScreenHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.largeTitle.weight(.semibold))
                if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing()
        }
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() })
    }
}

/// Shown when a screen needs a player storage and none is chosen.
struct NoStorageView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ContentUnavailableView {
            Label("No player connected", systemImage: "ipod")
        } description: {
            Text("Connect your Walkman with USB (it appears in Finder as a drive), or choose a folder that holds a copy of its storage.")
        } actions: {
            HStack {
                Button("Look again") { Task { await model.refreshStorages() } }
                Button("Choose a folder…") {
                    Task {
                        do {
                            let s = try await Core.shared.call("PickFolder")
                            if !s.isNull { model.root = s["root"].string }
                            await model.refreshStorages()
                        } catch { model.show(error) }
                    }
                }
            }
        }
    }
}

/// An image from a data: URL or http(s) URL string (covers come as data URLs).
struct RemoteImage: View {
    let source: String
    var body: some View {
        if source.hasPrefix("data:"), let img = Self.decode(source) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
        } else if let url = URL(string: source), source.hasPrefix("http") {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().aspectRatio(contentMode: .fill) } else { CoverPlaceholder() }
            }
        } else {
            CoverPlaceholder()
        }
    }

    private static let cache = NSCache<NSString, NSImage>()
    static func decode(_ s: String) -> NSImage? {
        if let hit = cache.object(forKey: s as NSString) { return hit }
        guard let comma = s.firstIndex(of: ","), let data = Data(base64Encoded: String(s[s.index(after: comma)...])),
              let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: s as NSString)
        return img
    }
}

struct CoverPlaceholder: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary)
        }
    }
}

/// A cover loaded lazily from an engine call that returns a data URL
/// (PcCover / PlayerCover), cached by key.
struct CoverView: View {
    let key: String
    let load: () async throws -> JSON
    @ViewState private var source = ""
    private static var cache: [String: String] = [:]

    var body: some View {
        RemoteImage(source: source)
            .task(id: key) {
                if let hit = Self.cache[key] { source = hit; return }
                source = ""
                if let s = try? await load().string, !s.isEmpty {
                    if Self.cache.count > 600 { Self.cache.removeAll() }
                    Self.cache[key] = s
                    if Task.isCancelled { return }
                    source = s
                }
            }
    }
}

/// Runs an engine call from a button and shows its error in place.
@MainActor
func run(_ model: AppModel, _ work: @escaping () async throws -> Void) {
    Task {
        do { try await work() } catch { model.show(error) }
    }
}
