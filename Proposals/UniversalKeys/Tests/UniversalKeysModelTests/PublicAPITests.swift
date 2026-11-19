import Foundation
import XCTest
import UniversalKeysModel

/// A normal package consumer must be able to construct, admit and inspect the model.
final class PublicAPITests: XCTestCase {
    func testOrdinaryImportCanUseCanonicalContract() throws {
        let bypass = Processor(identifier: "bypass.v1", parameters: [:])
        let instrument = Instrument(version: 1, id: UUID(), name: "External keyboard",
            representation: .externalMIDI,
            provenance: Provenance(source: .native, permissionNote: "Synthetic settings", redistribution: "unknown"),
            assets: [], zones: [], pipeline: Pipeline(compressor: bypass, eq: bypass, effects: [nil, nil, nil]),
            findings: [], instrumentType: .externalMIDI)
        let admitted = try Instrument.decodeValidated(instrument.encodedValidated())
        XCTAssertEqual(admitted.playability(), .requiresExternalMIDI)
        XCTAssertEqual(admitted.playability(in: PlaybackContext(externalMIDIDestinationAvailable: true)), .playableExternalMIDI)
        XCTAssertEqual(try admitted.contentFingerprint(), try instrument.contentFingerprint())
    }
}
