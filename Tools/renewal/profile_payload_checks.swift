import Foundation

// Concatenate ProvisioningProfilePayload.swift before this file and execute
// with Swift. Fixtures contain synthetic metadata, not real signed profiles.
struct ProfilePayloadCheckFailure: Error {
    let message: String
}

func checkProfilePayload(_ condition: Bool, _ message: String) throws {
    guard condition else { throw ProfilePayloadCheckFailure(message: message) }
}

func decodedProfilePayload(_ data: Data) throws -> [String: String]? {
    guard let payload = ProvisioningProfilePayload.extractPlist(data) else { return nil }
    return try PropertyListSerialization.propertyList(from: payload, format: nil) as? [String: String]
}

let syntheticProfile = ["Name": "Synthetic Mixtape fixture", "UUID": "synthetic-only"]
let directXML = try PropertyListSerialization.data(fromPropertyList: syntheticProfile, format: .xml, options: 0)
try checkProfilePayload(directXML.starts(with: Data("<?xml".utf8)), "Fixture must begin directly with XML")
let extractedXML = ProvisioningProfilePayload.extractPlist(directXML)
// Foundation's serializer can append a newline after </plist>; only the
// payload through the closing tag is expected from the XML extractor.
try checkProfilePayload(extractedXML?.starts(with: Data("<?xml".utf8)) == true, "Direct XML at offset zero must be extracted")
try checkProfilePayload(try decodedProfilePayload(directXML) == syntheticProfile, "Direct XML fields must survive extraction")

let directBinary = try PropertyListSerialization.data(fromPropertyList: syntheticProfile, format: .binary, options: 0)
try checkProfilePayload(ProvisioningProfilePayload.extractPlist(directBinary) == directBinary, "Binary plist bytes must remain intact")
try checkProfilePayload(try decodedProfilePayload(directBinary) == syntheticProfile, "Direct binary plist must decode")

let XMLLookingString = ["Literal": "<?xml this is data, not a plist></plist>"]
let binaryWithXMLString = try PropertyListSerialization.data(fromPropertyList: XMLLookingString, format: .binary, options: 0)
try checkProfilePayload(ProvisioningProfilePayload.extractPlist(binaryWithXMLString) == binaryWithXMLString, "XML-looking binary objects must not change extraction")

// A byte wrapper tests framing only. It is deliberately not a real CMS.
let wrapperPrefix = Data([0x30, 0x82, 0xff, 0x80, 0x00])
let wrapperSuffix = Data([0xff, 0xfe, 0x00, 0x80])
let wrappedXML = wrapperPrefix + directXML + wrapperSuffix
try checkProfilePayload(try decodedProfilePayload(wrappedXML) == syntheticProfile, "Non-UTF8 framing must not corrupt XML payload")
try checkProfilePayload(ProvisioningProfilePayload.extractPlist(wrappedXML) == extractedXML, "Wrapper bytes must not leak into extracted XML")

let withBOMAndWhitespace = Data([0xef, 0xbb, 0xbf, 0x20, 0x0a]) + directXML
try checkProfilePayload(try decodedProfilePayload(withBOMAndWhitespace) == syntheticProfile, "XML with byte-order mark and whitespace must decode")
try checkProfilePayload(ProvisioningProfilePayload.extractPlist(Data()) == nil, "Empty data must be rejected")
try checkProfilePayload(ProvisioningProfilePayload.extractPlist(Data("not a plist".utf8)) == nil, "Missing XML and binary header must be rejected")
try checkProfilePayload(ProvisioningProfilePayload.extractPlist(Data("<?xml version=\"1.0\"?><plist><dict>".utf8)) == nil, "Missing closing tag must be rejected")

let oversized = directXML + Data(repeating: 0, count: ProvisioningProfilePayload.maximumSize)
try checkProfilePayload(ProvisioningProfilePayload.extractPlist(oversized) == nil, "Oversized input must be rejected before extraction")
let atLimit = wrapperPrefix + directXML + Data(repeating: 0, count: ProvisioningProfilePayload.maximumSize - wrapperPrefix.count - directXML.count)
try checkProfilePayload(try decodedProfilePayload(atLimit) == syntheticProfile, "A bounded payload at the exact limit must decode")

// Extraction locates a candidate; malformed plist contents still fail the
// Foundation parser used by ProvisioningProfile before any fields are trusted.
let malformed = Data("<?xml version=\"1.0\"?><plist><dict><key>missing value</dict></plist>".utf8)
var malformedRejected = false
do { malformedRejected = try decodedProfilePayload(malformed) == nil } catch { malformedRejected = true }
try checkProfilePayload(malformedRejected, "Malformed XML must fail plist decoding")
var truncatedBinaryRejected = false
do { truncatedBinaryRejected = try decodedProfilePayload(Data("bplist00broken".utf8)) == nil } catch { truncatedBinaryRejected = true }
try checkProfilePayload(truncatedBinaryRejected, "Malformed binary plist must fail plist decoding")

print("Provisioning profile payload checks passed (synthetic XML/binary fixtures; CMS authentication not tested).")
