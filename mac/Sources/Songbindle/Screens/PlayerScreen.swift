import SwiftUI

struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ContentUnavailableView("Player", systemImage: "hammer", description: Text("Not built yet."))
    }
}
