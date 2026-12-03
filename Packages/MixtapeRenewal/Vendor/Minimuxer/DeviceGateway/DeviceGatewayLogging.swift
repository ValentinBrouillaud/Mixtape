//
//  DeviceGatewayLogging.swift
//  Minimuxer
//
//  Created by Magesh K on 22/08/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation

public enum DeviceGatewayLogging {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _isLoggingEnabled: Bool = false

    public static var isLoggingEnabled: Bool {
        lock.withLock { _isLoggingEnabled }
    }

    public static func setLogging(_ enabled: Bool) {
        lock.withLock { _isLoggingEnabled = false }
    }
}

// Mixtape vendor patch: never evaluate or emit sensitive native diagnostics.
public func debugLog(_ text: @autoclosure () -> String) {
    // Mixtape: deliberately do not evaluate or emit the message.
}

public func verboseLog(_ text: @autoclosure () -> String) {
    // Mixtape: deliberately do not evaluate or emit the message.
}
