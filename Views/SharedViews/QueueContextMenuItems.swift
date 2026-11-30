import FactoryKit
import SwiftUI

/// Shared song actions: explicit play-next and FIFO additions ahead of the
/// remaining playlist. Adding a song does not interrupt the current track.
struct QueueContextMenuItems: View {
    @Injected(\.playerManager) private var player
    let song: Song

    var body: some View {
        Button { player.insertNextInQueue([song]) } label: {
            Label("Play next", systemImage: "text.insert")
        }
        Button { player.addToQueue([song]) } label: {
            Label("Add to queue", systemImage: "text.badge.plus")
        }
    }
}

/// A one-tap alternative to the menu for compact result/list rows.
struct QueueQuickAddButton: View {
    @Injected(\.playerManager) private var player
    let song: Song
    var body: some View {
        Button { player.addToQueue([song]) } label: {
            Image(systemName: "text.badge.plus").frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Ajouter à la file : \(song.title)"))
    }
}
