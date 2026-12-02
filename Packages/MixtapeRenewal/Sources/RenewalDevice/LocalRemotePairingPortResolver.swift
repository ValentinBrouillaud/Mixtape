import Foundation
@preconcurrency import Network

/// Finds only this device's advertised Remote Pairing service. Discovery is
/// optional for classic Lockdown, and never starts a pairing or install flow.
enum LocalRemotePairingPortResolver {
    static func resolve() async -> UInt16? {
        let probe = LocalPortProbe()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                probe.start(continuation)
            }
        } onCancel: {
            probe.cancel()
        }
    }
}

/// Network callbacks and completion state are confined to this private serial
/// queue; the unchecked conformance does not expose mutable state to callers.
private final class LocalPortProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "mixtape.renewal.local-discovery.\(UUID().uuidString)")
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<UInt16?, Never>?
    private var deadline: DispatchWorkItem?
    private var finished = false
    private var connectionReady = false

    func start(_ continuation: CheckedContinuation<UInt16?, Never>) {
        queue.async {
            // Cancellation may be queued before continuation registration.
            guard !self.finished else { continuation.resume(returning: nil); return }
            self.continuation = continuation
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: parameters)
            self.browser = browser
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self, !self.finished, self.connection == nil else { return }
                // Never choose a different phone or host on the local network.
                guard let result = results.first(where: { result in
                    result.interfaces.contains(where: { $0.name == "lo0" && $0.type == .loopback })
                }), let loopback = result.interfaces.first(where: { $0.name == "lo0" && $0.type == .loopback }) else { return }
                self.connect(to: result.endpoint, interface: loopback)
            }
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.finish(nil) }
            }
            let deadline = DispatchWorkItem { [weak self] in self?.finish(nil) }
            self.deadline = deadline
            self.queue.asyncAfter(deadline: .now() + 2.5, execute: deadline)
            browser.start(queue: self.queue)
        }
    }

    func cancel() {
        queue.async { self.finish(nil) }
    }

    private func connect(to endpoint: NWEndpoint, interface: NWInterface) {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        parameters.requiredInterface = interface
        let connection = NWConnection(to: endpoint, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.finished else { return }
            switch state {
            case .ready:
                self.connectionReady = true
                self.completeIfResolved()
            case .failed, .cancelled:
                self.finish(nil)
            default:
                break
            }
        }
        connection.pathUpdateHandler = { [weak self] _ in
            self?.completeIfResolved()
        }
        connection.start(queue: queue)
    }

    private func completeIfResolved() {
        guard connectionReady, let endpoint = connection?.currentPath?.remoteEndpoint,
              case let .hostPort(_, port) = endpoint, port.rawValue != 0 else { return }
        finish(port.rawValue)
    }

    private func finish(_ port: UInt16?) {
        guard !finished else { return }
        finished = true
        deadline?.cancel()
        deadline = nil
        connection?.stateUpdateHandler = nil
        connection?.pathUpdateHandler = nil
        connection?.cancel()
        connection = nil
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        let waiting = continuation
        continuation = nil
        waiting?.resume(returning: port)
    }
}
