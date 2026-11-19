import Foundation
import CryptoKit
import XCTest
import UniversalKeysModel

final class HashReferenceTests: XCTestCase {
    func testSourceHashesAndFingerprintMatchIndependentSystemSHA256() throws {
        let source = Data((0..<1024).map { UInt8($0 % 256) })
        let sourceHash = CryptoKit.SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
        let bypass = Processor(identifier: "bypass.v1", parameters: [:])
        let value = Instrument(version: 1, id: UUID(), name: "Synthetic source",
            representation: .externalMIDI,
            provenance: Provenance(source: .native, sourceDocument: source, sourceSHA256: sourceHash,
                                   permissionNote: "Generated binary bytes", redistribution: "unknown"),
            assets: [], zones: [], pipeline: Pipeline(compressor: bypass, eq: bypass, effects: [nil, nil, nil]),
            findings: [], instrumentType: .externalMIDI)
        try value.validate()
        let bytes = try value.encodedValidated()
        let expected = CryptoKit.SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try value.contentFingerprint(), expected)
    }
}
