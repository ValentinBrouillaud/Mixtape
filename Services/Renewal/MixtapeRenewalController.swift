#if os(iOS)
import Foundation
import Observation
import UIKit
import BackgroundTasks
import FactoryKit
import RenewalCore
import RenewalApple
import RenewalDevice

@MainActor @Observable
final class MixtapeRenewalController {
    static let shared = MixtapeRenewalController()
    private(set) var installation: RenewalInstallation?
    private(set) var hasPairing = false
    private(set) var hasSession = false
    private(set) var sessionExpiresAt: Date?
    var sessionExpired: Bool { sessionExpiresAt.map { $0 <= Date() } ?? false }
    private(set) var hasCertificate = false
    private(set) var isBusy = false
    private(set) var awaitsHomeScreen = false
    private(set) var verificationRequested = false
    private(set) var status = "Configuration nécessaire"
    private(set) var lastVerified: Date?
    private(set) var automaticEnabled = false
    private(set) var hasUnconfirmedAttempt = false
    private(set) var profileDiagnostics: [String] = []
    private(set) var phoneConnection = "not_tested"
    private(set) var appleConnection = "not_attempted"
    var anisetteServer = "https://ani.sidestore.io"

    var diagnostic: String {
        (["Mixtape renewal diagnostic",
         "version: \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"))",
         "iOS: \(UIDevice.current.systemVersion)",
         "profileAvailable: \(installation != nil)",
         "widgetProfiles: \(installation?.extensions.count ?? 0)",
         "expires: \(installation?.earliestExpiration.ISO8601Format() ?? "unknown")",
         "pairingImported: \(hasPairing)", "appleSessionStored: \(hasSession)",
         "appleSessionExpires: \(sessionExpiresAt?.ISO8601Format() ?? "unspecified")",
         "certificateStored: \(hasCertificate)", "automaticEnabled: \(automaticEnabled)",
         "lastVerified: \(lastVerified?.ISO8601Format() ?? "none")",
         "unconfirmedAttempt: \(hasUnconfirmedAttempt)",
         "phoneConnection: \(phoneConnection)", "appleConnection: \(appleConnection)",
         "status: \(status)"] + profileDiagnostics).joined(separator: "\n")
    }

    @ObservationIgnored private let secrets = RenewalSecretStore()
    @ObservationIgnored private var verification: CheckedContinuation<AppleVerificationResponse, Never>?
    @ObservationIgnored private var staged: (current: RenewalInstallation, candidate: RenewalInstallation, device: String)?
    @ObservationIgnored private var workspace: URL?
    @ObservationIgnored private var backgroundIdentifier = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var processingTask: BGProcessingTask?
    @ObservationIgnored private var grantReleaseTask: Task<Void, Never>?
    @ObservationIgnored private var preparationGrant = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var automaticWork: Task<Void, Never>?
    @ObservationIgnored @Injected(\.playerManager) private var player
    @ObservationIgnored @Injected(\.downloadManager) private var downloads

    private init() {
        anisetteServer = UserDefaults.standard.string(forKey: "mixtape.renewal.server") ?? anisetteServer
        automaticEnabled = UserDefaults.standard.bool(forKey: "mixtape.renewal.automatic")
        reload()
    }

    static var taskIdentifier: String {
        let configured = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        return configured?.first(where: { $0.hasSuffix(".renewal.processing") })
            ?? "com.alexcding.mixtape.renewal.processing"
    }

    static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                shared.processingTask = processing
                let job = Task { @MainActor in
                    let result = await shared.attemptAutomaticRenewal()
                    shared.scheduleNextAttempt()
                    shared.completeProcessingTask(success: result)
                }
                processing.expirationHandler = {
                    job.cancel()
                    Task { @MainActor in
                        shared.releaseBackgroundGrant()
                        shared.completeProcessingTask(success: false)
                    }
                }
            }
        }
    }

    func reload() {
        let inspection = AppleRenewalClient.inspectInstalledProfiles(appURL: Bundle.main.bundleURL)
        installation = inspection.installation
        profileDiagnostics = inspection.diagnostics
        hasPairing = (try? secrets.read("pairing")) != nil
        hasSession = (try? secrets.read("session")) != nil
        if let data = try? secrets.read("session") {
            sessionExpiresAt = try? AppleRenewalClient.sessionExpiration(from: data)
        } else { sessionExpiresAt = nil }
        hasCertificate = (try? secrets.read("certificate")) != nil
        if let data = try? secrets.read("receipt"),
           let receipt = try? JSONDecoder().decode(RenewalVerificationReceipt.self, from: data) {
            lastVerified = receipt.verifiedAt
        }
        guard let installed = installation else {
            status = "Les profils de signature ne sont pas validés. Tu peux tester le jumelage et la connexion Apple ; le renouvellement reste bloqué. Partage le diagnostic pour identifier le profil concerné."
            return
        }
        hasUnconfirmedAttempt = false
        if let data = try? secrets.read("pending"),
           let pending = try? JSONDecoder().decode(RenewalPendingInstallation.self, from: data) {
            guard pending.launchIdentifier != RenewalProcess.launchIdentifier else {
                status = "Ferme complètement puis rouvre Mixtape pour vérifier la réinstallation."
                return
            }
            do {
                let receipt = try RenewalReceipt.verify(pending: pending, installed: installed, now: Date())
                try secrets.write(JSONEncoder().encode(receipt), key: "receipt")
                try secrets.delete("pending")
                lastVerified = receipt.verifiedAt
                status = "Renouvellement confirmé sur cet iPhone."
            } catch {
                hasUnconfirmedAttempt = true
                status = "La réinstallation précédente n’est pas confirmée. Aucun renouvellement réussi n’a été enregistré."
            }
        } else if !isBusy && !awaitsHomeScreen {
            status = sessionExpired ? "La session Apple a expiré. Reconnecte le compte dans ces réglages."
                : (hasSession && hasPairing ? "Prêt pour un premier essai" : "Configuration nécessaire")
        }
        scheduleNextAttempt()
    }

    func importPairing(from url: URL) {
        guard !isBusy && !awaitsHomeScreen else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0 && size <= 1024 * 1024 else { throw RenewalDeviceError.invalidPairingFile }
            let data = try Data(contentsOf: url)
            try RenewalDeviceClient.validatePairingData(data)
            try secrets.write(data, key: "pairing")
            // Only remove the transferred copy from this app's own Documents.
            // Never remove a source selected in iCloud or another provider.
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .resolvingSymlinksInPath().standardizedFileURL.path + "/"
            if url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(documents) {
                try? FileManager.default.removeItem(at: url)
            }
            hasPairing = true
            phoneConnection = "not_tested"
            status = "Jumelage importé. Active LocalDevVPN et teste la connexion."
        } catch { status = "Ce fichier de jumelage n’a pas pu être importé." }
    }

    func testConnection() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            guard let pairing = try secrets.read("pairing") else {
                throw RenewalDeviceError.invalidPairingFile
            }
            phoneConnection = "testing"
            status = "Connexion à l’iPhone…"
            let udid = try await RenewalDeviceClient.shared.connect(pairingData: pairing)
            if let installed = installation {
                guard installed.profiles.allSatisfy({ $0.deviceIdentifiers.contains(where: { $0.caseInsensitiveCompare(udid) == .orderedSame }) }) else {
                    throw RenewalDeviceError.unexpectedDevice
                }
                phoneConnection = "connected_identity_verified"
                status = "Connexion au service d’installation de cet iPhone réussie."
            } else {
                phoneConnection = "connected_profile_unverified"
                status = "Connexion à l’iPhone réussie. Les profils de signature restent non validés ; le renouvellement est bloqué."
            }
        } catch {
            let issue = error as? RenewalDeviceError
            phoneConnection = issue?.rawValue ?? "unknown_error"
            status = Self.connectionMessage(for: issue)
        }
        await RenewalDeviceClient.shared.disconnect()
    }

    func login(appleID: String, password: String) async {
        guard !isBusy && !awaitsHomeScreen else { return }
        isBusy = true
        defer { isBusy = false; respondToVerification(nil) }
        do {
            appleConnection = "connecting"
            status = "Connexion à Apple…"
            let client = try makeAppleClient()
            let result = try await client.login(appleID: appleID, password: password) { [weak self] _ in
                guard let self else { return .cancel }
                return await self.requestVerification()
            }
            try secrets.write(result.sessionData, key: "session")
            UserDefaults.standard.set(anisetteServer, forKey: "mixtape.renewal.server")
            hasSession = true
            sessionExpiresAt = result.expiresAt
            appleConnection = "session_stored"
            status = "Session Apple enregistrée sur cet iPhone."
        } catch {
            appleConnection = error is CancellationError ? "cancelled" : "not_completed"
            status = "Connexion Apple non terminée. Le test du jumelage est indépendant. Aucun mot de passe n’a été enregistré."
        }
    }

    func respondToVerification(_ code: String?) {
        let waiting = verification
        verification = nil
        verificationRequested = false
        if let code, code.count == 6, code.allSatisfy(\.isNumber) { waiting?.resume(returning: .code(code)) }
        else { waiting?.resume(returning: .cancel) }
    }

    func signOutApple() {
        guard !isBusy && !awaitsHomeScreen else { return }
        do {
            setAutomatic(false)
            try secrets.delete("session")
            hasSession = false
            appleConnection = "session_cleared"
            sessionExpiresAt = nil
            status = "Session Apple effacée. Le certificat reste conservé pour ne pas perdre sa clé privée."
        } catch { status = "La session Apple n’a pas pu être effacée." }
    }

    private func requestVerification() async -> AppleVerificationResponse {
        verificationRequested = true
        return await withCheckedContinuation { verification = $0 }
    }

    func setAutomatic(_ enabled: Bool) {
        guard !enabled || (lastVerified != nil && hasSession && !sessionExpired && hasPairing && hasCertificate) else { return }
        automaticEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "mixtape.renewal.automatic")
        if enabled { scheduleNextAttempt() }
        else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier) }
    }

    func clearUnconfirmedAttempt() {
        guard !isBusy && !awaitsHomeScreen, hasUnconfirmedAttempt,
              let data = try? secrets.read("pending"),
              let pending = try? JSONDecoder().decode(RenewalPendingInstallation.self, from: data),
              pending.launchIdentifier != RenewalProcess.launchIdentifier,
              let installed = installation,
              installed.app.identity == pending.current.app.identity else { return }
        do {
            try secrets.delete("pending")
            hasUnconfirmedAttempt = false
            status = "Tentative non confirmée effacée. Tu peux préparer un nouvel essai."
        } catch { status = "Le journal de la tentative n’a pas pu être effacé." }
    }

    func prepareRenewal(allowCertificateCreation: Bool) async {
        guard !isBusy && !awaitsHomeScreen else { return }
        guard !player.isPlaying && !downloads.isDownloading else {
            status = "Mets la lecture en pause et attends la fin des téléchargements."
            return
        }
        guard (try? secrets.read("pending")) == nil else {
            status = "La tentative précédente doit être vérifiée au prochain lancement avant de recommencer."
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let current = try AppleRenewalClient.readInstalledProfiles(appURL: Bundle.main.bundleURL)
            guard let pairing = try secrets.read("pairing"), let session = try secrets.read("session") else {
                throw RenewalAppleError.loginRequired
            }
            status = "Connexion au service d’installation…"
            let udid = try await RenewalDeviceClient.shared.connect(pairingData: pairing)
            guard current.profiles.allSatisfy({ $0.deviceIdentifiers.contains(where: { $0.caseInsensitiveCompare(udid) == .orderedSame }) }) else {
                throw RenewalDeviceError.unexpectedDevice
            }
            let client = try makeAppleClient()
            try await client.restoreSession(session)
            status = "Renouvellement des profils Apple…"
            let store = secrets
            let materials = try await client.prepare(current: current, deviceUDID: udid,
                existingPKCS12: store.read("certificate"), allowCertificateCreation: allowCertificateCreation,
                persistNewPKCS12: { data in try store.write(data, key: "certificate") })
            hasCertificate = true
            let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("MixtapeRenewal", isDirectory: true)
            let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            workspace = directory
            status = "Signature de Mixtape et de ses widgets…"
            let signed = try await client.signCopy(installedAppURL: Bundle.main.bundleURL, workspaceURL: directory, materials: materials)
            try Task.checkCancellation()
            guard !player.isPlaying && !downloads.isDownloading else { throw RenewalAppleError.cancelled }
            status = "Préparation de la réinstallation…"
            try await RenewalDeviceClient.shared.stage(appURL: signed, bundleIdentifier: current.app.identity.bundleIdentifier)
            staged = (current, materials.candidate, udid)
            awaitsHomeScreen = true
            status = "Signature préparée. Reviens à l’écran d’accueil pour terminer la réinstallation, puis rouvre Mixtape."
            if UIApplication.shared.applicationState == .background { await finishInBackground() }
        } catch {
            status = Self.message(for: error)
            hasCertificate = (try? secrets.read("certificate")) != nil
            await RenewalDeviceClient.shared.disconnect()
            cleanWorkspace()
        }
    }

    func didEnterBackground() {
        if awaitsHomeScreen {
            Task { await finishInBackground() }
        } else if automaticEnabled {
            guard automaticWork == nil, !isBusy, let installation else { return }
            let activity = RenewalActivity(isPlaying: player.isPlaying, isDownloading: downloads.isDownloading, isRenewalInProgress: isBusy)
            guard RenewalSchedule.decision(for: installation, now: Date(), activity: activity) == .renewNow else { return }
            preparationGrant = UIApplication.shared.beginBackgroundTask(withName: "MixtapeRenewalPreparation") { [weak self] in
                MainActor.assumeIsolated {
                    self?.automaticWork?.cancel()
                    self?.releasePreparationGrant()
                }
            }
            guard preparationGrant != .invalid else { scheduleNextAttempt(); return }
            automaticWork = Task {
                defer { releasePreparationGrant(); automaticWork = nil }
                _ = await attemptAutomaticRenewal()
                scheduleNextAttempt()
            }
        }
    }

    private func finishInBackground() async {
        guard awaitsHomeScreen, let staged,
              UIApplication.shared.applicationState == .background,
              !player.isPlaying && !downloads.isDownloading else { return }
        awaitsHomeScreen = false
        isBusy = true
        backgroundIdentifier = UIApplication.shared.beginBackgroundTask(withName: "MixtapeRenewal") { [weak self] in
            MainActor.assumeIsolated { self?.releaseBackgroundGrant() }
        }
        defer {
            isBusy = false
            grantReleaseTask?.cancel()
            grantReleaseTask = nil
            releaseBackgroundGrant()
        }
        do {
            try Task.checkCancellation()
            // An install service can wait for this app to suspend. Holding
            // either background grant until the install returns would create
            // a circular wait. Release both after dispatch time; this does not
            // mark the app renewed, which still requires a relaunch receipt.
            try await RenewalDeviceClient.shared.installStaged(bundleIdentifier: staged.current.app.identity.bundleIdentifier) { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.armInstallation(current: staged.current, candidate: staged.candidate, device: staged.device)
            }
        } catch {
            if self.staged != nil {
                awaitsHomeScreen = true
                status = "Installation différée. Mets la lecture en pause, attends les téléchargements et reviens à l’écran d’accueil."
            } else {
                status = "Réinstallation non confirmée. Ferme complètement puis rouvre Mixtape pour vérifier le profil installé."
            }
        }
    }

    private func armInstallation(current: RenewalInstallation, candidate: RenewalInstallation, device: String) async throws {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .background,
              !player.isPlaying && !downloads.isDownloading else { throw RenewalAppleError.cancelled }
        try await ListeningHistoryStore.shared.persistForRenewal()
        try await downloads.persistForRenewal()
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .background,
              !player.isPlaying && !downloads.isDownloading else { throw RenewalAppleError.cancelled }
        let pending = try RenewalPendingInstallation(current: current, candidate: candidate,
            deviceIdentifier: device, createdAt: Date())
        try secrets.write(JSONEncoder().encode(pending), key: "pending")
        self.staged = nil
        status = "Réinstallation demandée. La nouvelle signature sera vérifiée au prochain lancement."
        releaseGrantsAfterDispatch()
    }

    private func attemptAutomaticRenewal() async -> Bool {
        guard automaticEnabled, lastVerified != nil, let installation, !isBusy, !awaitsHomeScreen else { return true }
        let activity = RenewalActivity(isPlaying: player.isPlaying, isDownloading: downloads.isDownloading, isRenewalInProgress: isBusy)
        guard RenewalSchedule.decision(for: installation, now: Date(), activity: activity) == .renewNow else { return true }
        await prepareRenewal(allowCertificateCreation: false)
        return (try? secrets.read("pending")) != nil
    }

    private func releaseBackgroundGrant() {
        guard backgroundIdentifier != .invalid else { return }
        let identifier = backgroundIdentifier
        backgroundIdentifier = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }

    private func releaseGrantsAfterDispatch() {
        grantReleaseTask?.cancel()
        grantReleaseTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.releaseBackgroundGrant()
            self?.releasePreparationGrant()
            self?.completeProcessingTask(success: true)
        }
    }

    private func releasePreparationGrant() {
        guard preparationGrant != .invalid else { return }
        let identifier = preparationGrant
        preparationGrant = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }

    private func completeProcessingTask(success: Bool) {
        let task = processingTask
        processingTask = nil
        task?.setTaskCompleted(success: success)
    }

    private func scheduleNextAttempt() {
        guard automaticEnabled, let installation else { return }
        let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = max(Date().addingTimeInterval(6 * 3600),
            installation.earliestExpiration.addingTimeInterval(-RenewalSchedule.anticipationInterval))
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func makeAppleClient() throws -> AppleRenewalClient {
        guard let url = URL(string: anisetteServer) else { throw RenewalAppleError.invalidServer }
        let identity = try secrets.read("anisette").map { try JSONDecoder().decode(AnisetteIdentityState.self, from: $0) }
        let store = secrets
        return try AppleRenewalClient(anisetteServerURL: url, anisetteState: identity,
            persistAnisette: { value in try store.write(JSONEncoder().encode(value), key: "anisette") })
    }

    private func cleanWorkspace() {
        guard let workspace else { return }
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MixtapeRenewal", isDirectory: true).standardizedFileURL.path + "/"
        if workspace.standardizedFileURL.path.hasPrefix(root) { try? FileManager.default.removeItem(at: workspace) }
        self.workspace = nil
    }

    private static func message(for error: Error) -> String {
        if let device = error as? RenewalDeviceError { return connectionMessage(for: device) }
        if let safety = error as? RenewalSafetyError {
            switch safety {
            case .expirationNotExtended, .profileIdentifierUnchanged:
                return "Apple n’a pas encore prolongé les profils. Aucune réinstallation n’a été effectuée."
            default: return "Les nouveaux profils ne conservent pas l’identité et les droits de Mixtape. Réinstallation bloquée."
            }
        }
        if let apple = error as? RenewalAppleError {
            switch apple {
            case .certificateRequired: return "Le premier essai nécessite un certificat dédié à Mixtape."
            case .certificateCreationFailed: return "Apple n’a pas créé le certificat. Aucun certificat existant n’a été révoqué."
            case .certificateUnavailable: return "Le certificat Mixtape n’est pas disponible ou n’est plus valide sur le compte Apple."
            case .teamMismatch: return "Ce compte Apple ne correspond pas à la signature actuellement installée."
            case .loginRequired: return "Reconnecte ton compte Apple dans ces réglages."
            case .appNotRegistered, .deviceNotRegistered: return "Ce compte Apple ne retrouve pas les identifiants actuels de Mixtape ou de cet iPhone."
            default: return "La préparation n’a pas abouti. Aucune réinstallation n’a été demandée."
            }
        }
        return "La préparation n’a pas abouti. Vérifie le Wi-Fi, LocalDevVPN et le jumelage."
    }

    private static func connectionMessage(for issue: RenewalDeviceError?) -> String {
        switch issue {
        case .invalidPairingFile: return "Le fichier de jumelage n’est pas disponible ou n’est pas valide. Importe-le à nouveau."
        case .wifiUnavailable: return "Le moteur ne détecte pas de connexion Wi-Fi active. Vérifie le Wi-Fi de l’iPhone."
        case .vpnUnavailable: return "Aucun tunnel local compatible n’est détecté. Active LocalDevVPN puis recommence le test."
        case .tunnelUnreachable: return "Le tunnel est détecté, mais le service de cet iPhone reste inaccessible. Vérifie LocalDevVPN et l’accès au réseau local de Mixtape."
        case .pairingRejected: return "La session jumelée n’a pas pu être ouverte. Le fichier peut être périmé ou l’accès réseau de l’iPhone non préparé."
        case .transportUnavailable: return "Le transport local n’a pas pu démarrer. Ferme complètement Mixtape, active LocalDevVPN puis rouvre l’app."
        case .serviceUnavailable: return "Le service de l’iPhone ne fournit pas son identité. Le renouvellement reste bloqué."
        case .unexpectedDevice: return "L’iPhone joint ne correspond pas aux profils de signature installés. Renouvellement bloqué."
        case .cancelled: return "Test de connexion annulé."
        case .busy: return "Une opération de renouvellement est déjà en cours."
        default: return "La connexion à l’iPhone n’a pas abouti. Partage le diagnostic pour identifier l’étape bloquante."
        }
    }
}
#endif
