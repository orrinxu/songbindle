import SwiftUI

struct LyricsScreen: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ContentUnavailableView("Lyrics", systemImage: "hammer", description: Text("Not built yet."))
    }
}
