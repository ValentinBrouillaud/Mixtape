#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import RenewalCore

struct RenewalSettingsView: View {
    @State private var controller = MixtapeRenewalController.shared
    @State private var importing = false
    @State private var appleID = ""
    @State private var password = ""
    @State private var code = ""
    @State private var confirmCertificate = false

    var body: some View {
        Form {
            Section {
                Label("Prototype de renouvellement intégré", systemImage: "arrow.triangle.2.circlepath")
                Text("Le premier renouvellement doit être vérifié sur cet iPhone avant d’activer l’automatisation. LocalDevVPN et le Wi-Fi restent nécessaires.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Signature installée") {
                if let installation = controller.installation {
                    LabeledContent("Valide jusqu’au") {
                        Text(installation.earliestExpiration, format: .dateTime.day().month().hour().minute())
                    }
                    LabeledContent("Widgets", value: "\(installation.extensions.count)")
                } else {
                    Text("Profils de signature non validés. Le test du jumelage et la connexion Apple restent accessibles ; le renouvellement est bloqué. Le diagnostic précise le profil absent ou illisible.")
                }
                if let date = controller.lastVerified {
                    LabeledContent("Dernier renouvellement confirmé") {
                        Text(date, format: .dateTime.day().month().hour().minute())
                    }
                }
                HStack(alignment: .top) {
                    if controller.isBusy { ProgressView() }
                    Text(controller.status).font(.footnote).textSelection(.enabled)
                }
                if controller.hasUnconfirmedAttempt {
                    Button("Effacer la tentative non confirmée") { controller.clearUnconfirmedAttempt() }
                        .disabled(controller.isBusy)
                }
                ShareLink("Partager le diagnostic", item: controller.diagnostic)
            }

            Section {
                LabeledContent("Jumelage", value: controller.hasPairing ? "Importé" : "À configurer")
                Button("Importer le fichier de jumelage") { importing = true }
                    .disabled(controller.isBusy || controller.awaitsHomeScreen)
                Link("Préparer le jumelage sur un ordinateur", destination: URL(string: "https://github.com/ValentinBrouillaud/Mixtape/blob/codex/ios18-renewal-prototype/Tools/renewal/INSTALLATION-iOS18.txt")!)
                Link("Configurer LocalDevVPN", destination: URL(string: "https://docs.sidestore.io/docs/installation/prerequisites.html")!)
                Button("Tester la connexion à cet iPhone") {
                    Task { await controller.testConnection() }
                }.disabled(!controller.hasPairing || controller.isBusy || controller.awaitsHomeScreen)
            } header: { Text("1. Connexion à l’iPhone") }
            footer: { Text("Cette préparation est nécessaire la première fois. Un nouveau jumelage peut être demandé après une mise à jour d’iOS.") }

            Section {
                if controller.hasSession { Label("Session Apple enregistrée", systemImage: "checkmark.circle") }
                if let expiration = controller.sessionExpiresAt {
                    LabeledContent("Session valide jusqu’au") {
                        Text(expiration, format: .dateTime.day().month().hour().minute())
                    }
                }
                TextField("Compte Apple", text: $appleID)
                    .textContentType(.username).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Mot de passe", text: $password).textContentType(.password)
                Button(controller.hasSession ? "Reconnecter le compte Apple" : "Se connecter à Apple") {
                    let submittedPassword = password
                    password = ""
                    Task { await controller.login(appleID: appleID, password: submittedPassword) }
                }.disabled(appleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || controller.isBusy || controller.awaitsHomeScreen)
                if controller.hasSession {
                    Button("Effacer la session Apple", role: .destructive) { controller.signOutApple() }
                        .disabled(controller.isBusy || controller.awaitsHomeScreen)
                }
                DisclosureGroup("Connexion avancée") {
                    TextField("Serveur d’assistance HTTPS", text: $controller.anisetteServer)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(controller.isBusy || controller.awaitsHomeScreen)
                    Text("Le serveur d’assistance fournit les données nécessaires à l’authentification Apple. Le mot de passe n’est pas mémorisé par Mixtape ; la session et la clé de signature sont conservées dans le trousseau de cet iPhone.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("2. Compte de signature") }
            footer: { Text("Utilise le même compte Apple que celui employé pour installer Mixtape avec Sideloadly. Apple peut demander une nouvelle connexion si la session expire ; son échéance est affichée lorsqu’elle est fournie.") }

            Section {
                Button("Renouveler maintenant") {
                    if controller.hasCertificate {
                        Task { await controller.prepareRenewal(allowCertificateCreation: false) }
                    } else { confirmCertificate = true }
                }
                .disabled(controller.installation == nil || !controller.hasSession || !controller.hasPairing || controller.isBusy || controller.awaitsHomeScreen)
                Toggle("Renouvellement automatique", isOn: Binding(
                    get: { controller.automaticEnabled }, set: { controller.setAutomatic($0) }
                ))
                .disabled(controller.isBusy || (!controller.automaticEnabled &&
                    (controller.lastVerified == nil || !controller.hasSession || controller.sessionExpired)))
            } header: { Text("3. Renouvellement") }
            footer: {
                Text("La réinstallation peut fermer Mixtape. Mets la lecture en pause et attends la fin des téléchargements. Après préparation, reviens à l’écran d’accueil puis rouvre Mixtape pour vérifier le nouveau profil. L’automatisation tentera ensuite un renouvellement dans les trois jours précédant l’expiration, selon le temps accordé par iOS.")
            }
        }
        .navigationTitle("Renouvellement")
        .navigationBarTitleDisplayMode(.inline)
        .mixtapeScreenStyle()
        .onAppear { controller.reload() }
        .onDisappear { password = "" }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { controller.importPairing(from: url) }
        }
        .confirmationDialog("Créer un certificat dédié à Mixtape ?", isPresented: $confirmCertificate, titleVisibility: .visible) {
            Button("Créer le certificat et préparer le renouvellement") {
                Task { await controller.prepareRenewal(allowCertificateCreation: true) }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Mixtape demandera un certificat de développement à Apple et conservera sa clé sur cet iPhone. Si Apple refuse, aucun certificat existant ne sera révoqué.")
        }
        .sheet(isPresented: Binding(get: { controller.verificationRequested }, set: { if !$0 { controller.respondToVerification(nil) } })) {
            NavigationStack {
                Form {
                    Text("Saisis le code à six chiffres envoyé par Apple.")
                    TextField("Code de vérification", text: $code)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    Button("Valider") {
                        controller.respondToVerification(code)
                        code = ""
                    }.disabled(code.count != 6 || !code.allSatisfy(\.isNumber))
                }
                .navigationTitle("Vérification Apple")
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { controller.respondToVerification(nil); code = "" }
                } }
            }
            .presentationDetents([.medium])
            .interactiveDismissDisabled(controller.isBusy)
        }
    }
}
#endif
