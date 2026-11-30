import Foundation
import Network

/// NWPathMonitor owns its callback queue; only immutable values cross into the app actor.
nonisolated final class DownloadNetworkObserver: @unchecked Sendable {
    private let monitor = NWPathMonitor()

    init(onChange: @escaping @Sendable (Bool, Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            onChange(path.status == .satisfied,
                     path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
    }

    deinit { monitor.cancel() }
}
