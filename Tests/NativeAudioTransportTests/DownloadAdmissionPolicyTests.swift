import Foundation
import XCTest
@testable import NativeAudioTransport

final class DownloadAdmissionPolicyTests: XCTestCase {
    func testUnknownAndOfflinePathsWaitBeforeResolvingAudio() {
        XCTAssertEqual(DownloadAdmissionPolicy.networkBlock(known: false, connected: true, wifi: true, wifiOnly: false), .checkingConnection)
        XCTAssertEqual(DownloadAdmissionPolicy.networkBlock(known: true, connected: false, wifi: true, wifiOnly: false), .offline)
    }

    func testWiFiOnlyRejectsCellularAndAllowsWiFi() {
        XCTAssertEqual(DownloadAdmissionPolicy.networkBlock(known: true, connected: true, wifi: false, wifiOnly: true), .wifiRequired)
        XCTAssertNil(DownloadAdmissionPolicy.networkBlock(known: true, connected: true, wifi: true, wifiOnly: true))
        XCTAssertNil(DownloadAdmissionPolicy.networkBlock(known: true, connected: true, wifi: false, wifiOnly: false))
    }

    func testQuotaAccountsForOtherReservedFiles() {
        XCTAssertEqual(DownloadAdmissionPolicy.storageBlock(completed: 300, reserved: 100, required: 101,
            limit: 500, freeDisk: nil), .storageLimit)
        XCTAssertNil(DownloadAdmissionPolicy.storageBlock(completed: 300, reserved: 100, required: 100,
            limit: 500, freeDisk: nil))
    }

    func testLoweringQuotaBelowExistingLibraryBlocksWithoutDeletingAnything() {
        XCTAssertEqual(DownloadAdmissionPolicy.storageBlock(completed: 600, reserved: 0, required: 1,
            limit: 500, freeDisk: nil), .storageLimit)
        XCTAssertEqual(DownloadAdmissionPolicy.maximumTransferBytes(completed: 600, reserved: 0,
            limit: 500, freeDisk: nil), 0)
    }

    func testDiskBudgetIncludesNormalizationWorkspaceAndSafetyReserve() {
        let freeDisk: Int64 = 100_000_000 + 3 * 100
        XCTAssertNil(DownloadAdmissionPolicy.storageBlock(completed: 0, reserved: 20, required: 80,
            limit: nil, freeDisk: freeDisk))
        XCTAssertEqual(DownloadAdmissionPolicy.storageBlock(completed: 0, reserved: 20, required: 81,
            limit: nil, freeDisk: freeDisk), .diskSpace)
        XCTAssertEqual(DownloadAdmissionPolicy.maximumTransferBytes(completed: 0, reserved: 20,
            limit: nil, freeDisk: freeDisk), 80)
    }

    func testUnboundedPreferenceStillHonorsTransportAndDiskLimits() {
        XCTAssertEqual(DownloadAdmissionPolicy.maximumTransferBytes(completed: .max, reserved: 0,
            limit: nil, freeDisk: nil), 200_000_000)
        XCTAssertEqual(DownloadAdmissionPolicy.maximumTransferBytes(completed: 0, reserved: 0,
            limit: nil, freeDisk: 99_000_000), 0)
    }

    func testOverflowCannotBypassQuotaOrWorkspaceChecks() {
        XCTAssertEqual(DownloadAdmissionPolicy.storageBlock(completed: .max, reserved: 1, required: 1,
            limit: .max, freeDisk: nil), .storageLimit)
        XCTAssertEqual(DownloadAdmissionPolicy.storageBlock(completed: 0, reserved: .max, required: .max,
            limit: nil, freeDisk: .max), .diskSpace)
    }

    func testOnlySupportedStoragePreferencesAreRestored() {
        XCTAssertNil(DownloadPreferences(storageLimitMegabytes: -1).storageLimitBytes)
        XCTAssertNil(DownloadPreferences(storageLimitMegabytes: 12345).storageLimitBytes)
        XCTAssertEqual(DownloadPreferences(storageLimitMegabytes: 500).storageLimitBytes, 500_000_000)
        XCTAssertEqual(DownloadPreferences(storageLimitMegabytes: 10000).storageLimitBytes, 10_000_000_000)
        XCTAssertFalse(DownloadPreferences().wifiOnly)
    }
}
