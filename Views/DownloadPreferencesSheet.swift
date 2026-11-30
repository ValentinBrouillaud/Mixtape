import SwiftUI

struct DownloadPreferencesSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form { DownloadPreferencesSection() }
                .mixtapeScreenStyle()
                .navigationTitle("Réseau et stockage")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Terminé") { dismiss() } }
                }
        }
    }
}
