import FactoryKit
import SwiftUI

struct MixtapePlaybackSettingsSection: View {
    @Injected(\.playerManager) private var player
    @AppStorage("mixtape.v41.prepareNextTrack") private var prepareNext = true
    @AppStorage("mixtape.v41.softTransitions") private var softTransitions = false

    var body: some View {
        Section {
            NavigationLink { MixtapeSleepTimerView() } label: {
                Label("Minuteur d’arrêt", systemImage: "moon.zzz")
            }
            Toggle("Préparer le prochain titre", isOn: $prepareNext)
            Toggle("Transitions douces", isOn: $softTransitions)
        } header: { Text("Confort d’écoute") }
        footer: {
            Text("La préparation anticipe la recherche du prochain flux du lecteur natif, sans télécharger un morceau dans la bibliothèque. Les transitions atténuent brièvement le début et la fin des titres natifs ; elles ne superposent pas les morceaux.")
        }
        .onChange(of: prepareNext) { _, _ in player.refreshPlaybackComfortPreferences() }
        .onChange(of: softTransitions) { _, _ in player.refreshPlaybackComfortPreferences() }
    }
}

struct MixtapeSleepTimerView: View {
    @Injected(\.playerManager) private var player
    @AppStorage("mixtape.v41.sleepFadeOut") private var fadeOut = true

    var body: some View {
        Form {
            Section {
                if let plan = player.sleepTimerPlan {
                    MixtapeSleepTimerStatus(plan: plan)
                    Button("Annuler le minuteur", role: .destructive) { player.cancelSleepTimer() }
                } else {
                    Text("Aucun minuteur actif").foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach([15, 30, 60], id: \.self) { minutes in
                    Button("Dans \(minutes) minutes") { player.setSleepTimer(minutes: minutes, fadesOut: fadeOut) }
                }
                Button("À la fin du morceau") { player.setSleepTimerAtTrackEnd(fadesOut: fadeOut) }
                    .disabled(player.currentTrack == nil)
            } header: { Text("Arrêter la lecture") }
            Section {
                Toggle("Baisser progressivement le volume", isOn: $fadeOut)
            } footer: {
                Text("La baisse s’effectue pendant les dix dernières secondes, puis le volume habituel est conservé pour la prochaine écoute. Le minuteur s’applique à la session en cours et n’est pas réactivé après fermeture de l’application.")
            }
        }
        .navigationTitle("Minuteur d’arrêt")
        .mixtapeScreenStyle()
    }
}

struct MixtapeSleepTimerStatus: View {
    let plan: MixtapeSleepTimerPlan
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack {
                Label("Arrêt programmé", systemImage: "moon.zzz.fill")
                Spacer()
                switch plan.mode {
                case .endOfTrack: Text("Fin du morceau")
                case .deadline:
                    let seconds = Int(plan.remaining(at: context.date) ?? 0)
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
        }
    }
}

struct MixtapeSleepTimerButton: View {
    @Injected(\.playerManager) private var player
    @State private var showTimer = false
    var body: some View {
        Button { showTimer = true } label: {
            Image(systemName: player.sleepTimerPlan == nil ? "moon.zzz" : "moon.zzz.fill")
                .font(.system(size: 18))
                .foregroundStyle(player.sleepTimerPlan == nil ? Color.secondary : MixtapePalette.accent)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Minuteur d’arrêt")
        .sheet(isPresented: $showTimer) {
            NavigationStack {
                MixtapeSleepTimerView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Fermer") { showTimer = false } }
                    }
            }
        }
    }
}
