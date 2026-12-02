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
    private(set) var hasCertificate = false
    private(set) var isBusy = false
    private(set) var awaitsHomeScreen = false
    private(set) var verificationRequested = false
    private(set) var status = "Configuration nécessaire"
    private(set) var lastVerified: Date?
    private(set) var automaticEnabled = false
    private(set) var hasUnconfirmedAttempt = false
    var anisetteServer = "https://ani.sidestore.io"

    @ObservationIgnored private let secrets = RenewalSecretStore()
    @ObservationIgnored private var verification: CheckedContinuation<AppleVerificationResponse, Never>?
    @ObservationIgnored private var staged: (current: RenewalInstallation, candidate: RenewalInstallation, device: String)?
    @ObservationIgnored private var workspace: URL?
    @ObservationIgnored private var backgroundIdentifier = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var processingTask: BGProcessingTask?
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
        installation = try? AppleRenewalClient.readInstalledProfiles(appURL: Bundle.main.bundleURL)
        hasPairing = (try? secrets.read("pairing")) != nil
        hasSession = (try? secrets.read("session")) != nil
        hasCertificate = (try? secrets.read("certificate")) != nil
        if let data = try? secrets.read("receipt"),
           let receipt = try? JSONDecoder().decode(RenewalVerificationReceipt.self, from: data) {
            lastVerified = receipt.verifiedAt
        }
        guard let installed = installation else {
            status = "Le profil de signature installé n’est pas disponible."
            return
        }
        if let data = try? secrets.read("pending"),
           let pending = try? JSONDecoder().decode(RenewalPendingInstallation.self, from: data),
           pending.launchIdentifier != RenewalProcess.launchIdentifier {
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
            status = hasSession && hasPairing ? "Prêt pour un premier essai" : "Configuration nécessaire"
        }
        scheduleNextAttempt()
    }

    func importPairing(from url: URL) {
        guard !isBusy else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0 && size <= 1024 * 1024 else { throw RenewalDeviceError.invalidPairingFile }
            let data = try Data(contentsOf: url)
            guard (try PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
                throw RenewalDeviceError.invalidPairingFile
            }
            try secrets.write(data, key: "pairing")
            hasPairing = true
            status = "Jumelage importé. Active LocalDevVPN et teste la connexion."
        } catch { status = "Ce fichier de jumelage n’a pas pu être importé." }
    }

    func testConnection() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            guard let pairing = try secrets.read("pairing"), let installed = installation else {
                throw RenewalDeviceError.invalidPairingFile
            }
            status = "Connexion à l’iPhone…"
            let udid = try await RenewalDeviceClient.shared.connect(pairingData: pairing)
            guard installed.profiles.allSatisfy({ $0.deviceIdentifiers.contains(where: { $0.caseInsensitiveCompare(udid) == .orderedSame }) }) else {
                throw RenewalDeviceError.unexpectedDevice
            }
            status = "Connexion au service d’installation de cet iPhone réussie."
        } catch { status = "Connexion impossible. Vérifie le Wi-Fi, LocalDevVPN et le fichier de jumelage adapté à iOS." }
        await RenewalDeviceClient.shared.disconnect()
    }

    func login(appleID: String, password: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false; respondToVerification(nil) }
        do {
            status = "Connexion à Apple…"
            let client = try makeAppleClient()
            let result = try await client.login(appleID: appleID, password: password) { [weak self] _ in
                guard let self else { return .cancel }
                return await self.requestVerification()
            }
            try secrets.write(result.sessionData, key: "session")
            UserDefaults.standard.set(anisetteServer, forKey: "mixtape.renewal.server")
            hasSession = true
            status = "Session Apple enregistrée sur cet iPhone."
        } catch { status = "Connexion Apple non terminée. Aucun mot de passe n’a été enregistré." }
    }

    func respondToVerification(_ code: String?) {
        let waiting = verification
        verification = nil
        verificationRequested = false
        if let code, code.count == 6, code.allSatisfy(\.isNumber) { waiting?.resume(returning: .code(code)) }
        else { waiting?.resume(returning: .cancel) }
    }

    private func requestVerification() async -> AppleVerificationResponse {
        verificationRequested = true
        return await withCheckedContinuation { verification = $0 }
    }

    func setAutomatic(_ enabled: Bool) {
        guard !enabled || lastVerified != nil else { return }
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
            Task {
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
            Task { @MainActor in self?.releaseBackgroundGrant() }
        }
        defer {
            isBusy = false
            releaseBackgroundGrant()
        }
        do {
            try Task.checkCancellation()
            try await ListeningHistoryStore.shared.persistForRenewal()
            try await downloads.persistForRenewal()
            try Task.checkCancellation()
            guard UIApplication.shared.applicationState == .background,
                  !player.isPlaying && !downloads.isDownloading else { throw RenewalAppleError.cancelled }
            let pending = try RenewalPendingInstallation(current: staged.current, candidate: staged.candidate,
                deviceIdentifier: staged.device, createdAt: Date())
            try secrets.write(JSONEncoder().encode(pending), key: "pending")
            self.staged = nil
            status = "Réinstallation demandée. La nouvelle signature sera vérifiée au prochain lancement."
            // An install service can wait for this app to suspend. Holding
            // either background grant until the install returns would create
            // a circular wait. Release both after dispatch time; this does not
            // mark the app renewed, which still requires a relaunch receipt.
            let release = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self?.releaseBackgroundGrant()
                self?.completeProcessingTask(success: true)
            }
            defer { release.cancel() }
            try await RenewalDeviceClient.shared.installStaged(bundleIdentifier: staged.current.app.identity.bundleIdentifier)
        } catch { status = "Réinstallation non confirmée. Rouvre Mixtape pour vérifier le profil installé." }
    }

    private func attemptAutomaticRenewal() async -> Bool {
        guard automaticEnabled, lastVerified != nil, let installation, !isBusy, !awaitsHomeScreen else { return false }
        let activity = RenewalActivity(isPlaying: player.isPlaying, isDownloading: downloads.isDownloading, isRenewalInProgress: isBusy)
        guard RenewalSchedule.decision(for: installation, now: Date(), activity: activity) == .renewNow else { return false }
        await prepareRenewal(allowCertificateCreation: false)
        return (try? secrets.read("pending")) != nil
    }

    private func releaseBackgroundGrant() {
        guard backgroundIdentifier != .invalid else { return }
        let identifier = backgroundIdentifier
        backgroundIdentifier = .invalid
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
}
#endif
