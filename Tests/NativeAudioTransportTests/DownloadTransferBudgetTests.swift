import Foundation
import Testing
@testable import NativeAudioTransport

@Suite(.serialized)
struct DownloadTransferBudgetTests {
    @Test func serverCannotExceedTheAvailableStorageBudgetEvenWithAStaleSizeHint() async throws {
        let fixture = try AudioHTTPFixture()
        defer { fixture.stop() }
        for path in ["range", "whole", "clipped"] {
            do {
                let unexpected = try await MixtapeHTTPAudioTransfer.fetch(url: fixture.url(path), expectedBytes: 1,
                    userAgent: "MixtapeTransportTests/1.0", allowsCellularAccess: false, maximumBytes: 16_000,
                    progress: { _ in })
                try? FileManager.default.removeItem(at: unexpected)
                Issue.record("An over-budget file must not be accepted")
            } catch MixtapeHTTPAudioTransfer.Failure.invalidSize {
                // Both ignored ranges and declared totals must respect the actual budget.
            }
        }
    }

    @Test func exactBudgetBoundaryStillAcceptsACompleteValidatedTransfer() async throws {
        let fixture = try AudioHTTPFixture()
        defer { fixture.stop() }
        let file = try await MixtapeHTTPAudioTransfer.fetch(url: fixture.url("range"), expectedBytes: 0,
            userAgent: "MixtapeTransportTests/1.0", maximumBytes: Int64(AudioHTTPFixture.expected.count),
            progress: { _ in })
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try Data(contentsOf: file) == AudioHTTPFixture.expected)
    }
}
