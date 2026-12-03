import Foundation

/// Extracts bounded plist bytes for metadata decoding. This does not decode or
/// authenticate a CMS signature; iOS still validates provisioning at install.
enum ProvisioningProfilePayload {
    static let maximumSize = 1024 * 1024
    private static let binaryHeader = Data("bplist00".utf8)
    private static let xmlHeader = Data("<?xml".utf8)
    private static let xmlEnd = Data("</plist>".utf8)

    static func extractPlist(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= maximumSize else { return nil }
        // A direct binary plist must remain byte-for-byte intact. Its object
        // table can itself contain strings looking like XML declarations.
        if data.starts(with: binaryHeader) { return data }
        guard let start = data.range(of: xmlHeader),
              let end = data.range(of: xmlEnd, in: start.upperBound..<data.endIndex)
        else { return nil }
        // Work on bytes: DER framing before/after an XML payload need not be
        // valid UTF-8. Also handle a direct XML plist beginning at offset zero.
        return data.subdata(in: start.lowerBound..<end.upperBound)
    }
}
