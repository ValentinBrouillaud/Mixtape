//
//  MinimuxerCommonLogging.swift
//  MinimuxerCommon
//
//  Created by Magesh K on 03/09/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation

public enum MinimuxerCommonLogging {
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
func debugLog(_ text: @autoclosure () -> String) {
    // Mixtape: deliberately do not evaluate or emit the message.
}

func verboseLog(_ text: @autoclosure () -> String) {
    // Mixtape: deliberately do not evaluate or emit the message.
}
