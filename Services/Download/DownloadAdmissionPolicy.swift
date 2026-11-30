import Foundation

/// Queue policy only. It never deletes existing music or changes transport validation.
nonisolated enum DownloadAdmissionPolicy {
    static let diskReserve: Int64 = 100_000_000
    static let unknownFileReservation: Int64 = 200_000_000

    enum BlockReason: String, Equatable, Sendable {
        case checkingConnection, offline, wifiRequired, storageLimit, diskSpace

        var message: String {
            switch self {
            case .checkingConnection: "Vérification de la connexion…"
            case .offline: "En attente d’une connexion"
            case .wifiRequired: "En attente du Wi-Fi"
            case .storageLimit: "Limite de stockage atteinte"
            case .diskSpace: "Espace libre insuffisant"
            }
        }
    }

    static func networkBlock(known: Bool, connected: Bool, wifi: Bool, wifiOnly: Bool) -> BlockReason? {
        if !known { return .checkingConnection }
        if !connected { return .offline }
        if wifiOnly && !wifi { return .wifiRequired }
        return nil
    }

    static func storageBlock(completed: Int64, reserved: Int64, required: Int64,
                             limit: Int64?, freeDisk: Int64?) -> BlockReason? {
        let needed = max(0, required)
        if let limit, limit > 0 {
            let used = max(0, completed)
            let held = max(0, reserved)
            if used > limit || held > limit - min(limit, used)
                || needed > remaining(capacity: limit, used: used, reserved: held) { return .storageLimit }
        }
        // Temporary source + normalization output + conversion workspace.
        if let freeDisk, freeDisk >= 0 {
            let work = multiplying(adding(max(0, reserved), needed), by: 3)
            if work == .max || adding(work, diskReserve) > freeDisk { return .diskSpace }
        }
        return nil
    }

    static func maximumTransferBytes(completed: Int64, reserved: Int64, limit: Int64?, freeDisk: Int64?) -> Int64 {
        var maximum = unknownFileReservation
        if let limit, limit > 0 { maximum = min(maximum, remaining(capacity: limit, used: completed, reserved: reserved)) }
        if let freeDisk, freeDisk >= 0 {
            let workspaceCapacity = remaining(capacity: freeDisk, used: diskReserve, reserved: 0) / 3
            maximum = min(maximum, remaining(capacity: workspaceCapacity, used: reserved, reserved: 0))
        }
        return maximum
    }

    private static func remaining(capacity: Int64, used: Int64, reserved: Int64) -> Int64 {
        let available = max(0, capacity - min(max(0, capacity), max(0, used)))
        return available - min(available, max(0, reserved))
    }

    private static func adding(_ first: Int64, _ second: Int64) -> Int64 {
        let value = first.addingReportingOverflow(second)
        return value.overflow ? .max : value.partialValue
    }
    private static func multiplying(_ value: Int64, by factor: Int64) -> Int64 {
        let result = value.multipliedReportingOverflow(by: factor)
        return result.overflow ? .max : result.partialValue
    }
}
