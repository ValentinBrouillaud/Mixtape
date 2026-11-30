import Foundation

nonisolated struct DownloadPreferences: Equatable, Sendable {
    static let wifiOnlyKey = "mixtape.v41.downloads.wifiOnly"
    static let storageLimitMegabytesKey = "mixtape.v41.downloads.storageLimitMegabytes"
    static let supportedLimits = [0, 500, 1000, 2000, 5000, 10000]

    var wifiOnly: Bool
    var storageLimitMegabytes: Int

    init(wifiOnly: Bool = false, storageLimitMegabytes: Int = 0) {
        self.wifiOnly = wifiOnly
        self.storageLimitMegabytes = Self.supportedLimits.contains(storageLimitMegabytes) ? storageLimitMegabytes : 0
    }

    init(defaults: UserDefaults) {
        self.init(wifiOnly: defaults.bool(forKey: Self.wifiOnlyKey),
                  storageLimitMegabytes: defaults.integer(forKey: Self.storageLimitMegabytesKey))
    }

    var storageLimitBytes: Int64? {
        storageLimitMegabytes > 0 ? Int64(storageLimitMegabytes) * 1_000_000 : nil
    }
}
