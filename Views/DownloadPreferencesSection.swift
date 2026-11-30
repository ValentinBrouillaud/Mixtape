import FactoryKit
import SwiftUI

/// Insert directly into the Settings form.
struct DownloadPreferencesSection: View {
    @Injected(\.downloadManager) private var downloads
    @AppStorage(DownloadPreferences.wifiOnlyKey) private var wifiOnly = false
    @AppStorage(DownloadPreferences.storageLimitMegabytesKey) private var storageLimit = 0

    var body: some View {
        Section {
            Toggle("Télécharger en Wi-Fi uniquement", isOn: $wifiOnly)
            Picker("Limite des téléchargements", selection: $storageLimit) {
                Text("Sans limite").tag(0)
                Text("500 Mo").tag(500)
                Text("1 Go").tag(1000)
                Text("2 Go").tag(2000)
                Text("5 Go").tag(5000)
                Text("10 Go").tag(10000)
            }
            LabeledContent("Musique enregistrée", value: downloads.totalDownloadSizeDisplay)
        } header: {
            Text("Réseau et stockage")
        } footer: {
            Text("Les téléchargements attendent le Wi-Fi ou l’espace nécessaire. Aucune musique n’est supprimée automatiquement. Après une interruption, le fichier en cours peut recommencer au début.")
        }
        .onChange(of: wifiOnly) { _, _ in downloads.refreshDownloadPolicy() }
        .onChange(of: storageLimit) { _, _ in downloads.refreshDownloadPolicy() }
    }
}
