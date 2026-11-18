import XCTest
@testable import UniversalKeysModel
final class InstrumentTests: XCTestCase {
    func fixture() -> Instrument {
        let hash = String(repeating: "a", count: 64)
        let bypass = Processor(identifier: "bypass.v1", parameters: [:])
        return Instrument(version: 1, id: UUID(), name: "Synthetic", representation: .approximation,
            provenance: Provenance(source: .sample, sourceDocument: Data([0, 255, 1]), permissionNote: "Generated fixture", redistribution: "unknown"),
            assets: [Asset(sha256: hash, byteCount: 100, path: "samples/\(hash).wav")],
            zones: [Zone(asset: hash, root: 60, low: 0, high: 127, velocityLow: 1, velocityHigh: 127, start: 0, end: 10, tuningCents: 0)],
            pipeline: Pipeline(compressor: bypass, eq: bypass, effects: [nil, nil, nil]), findings: [])
    }
    func testRoundTripPreservesOpaqueSource() throws {
        let value = fixture()
        XCTAssertEqual(try Instrument.decodeValidated(JSONEncoder().encode(value)), value)
    }
    func testFutureVersionBeforePayload() {
        XCTAssertThrowsError(try Instrument.decodeValidated(Data(#"{"version":2,"zones":"future"}"#.utf8))) {
            guard case ModelError.unsupportedVersion = $0 else { return XCTFail("Wrong refusal: \($0)") }
        }
    }
    func testRejectsInvalidDependenciesAndPaths() {
        var value = fixture(); value.zones[0].asset = "missing"
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.assets[0].path = "../sample.wav"
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.assets.append(value.assets[0])
        XCTAssertThrowsError(try value.validate())
    }
    func testRejectsInvalidMusicalState() {
        var value = fixture(); value.zones[0].low = 90; value.zones[0].high = 60
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.zones[0].loopStart = 3
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.pipeline.effects.append(nil)
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.pipeline.eq.parameters["gain"] = .infinity
        XCTAssertThrowsError(try value.validate())
    }
    func testNoVerificationOrRightsByDefault() {
        var value = fixture(); value.representation = .nativeVerified
        XCTAssertThrowsError(try value.validate())
        XCTAssertEqual(fixture().provenance.redistribution, "unknown")
    }
}
