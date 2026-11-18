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

    // MARK: - F03 model contract

    func testRejectsUnknownTopLevelField() throws {
        let data = try JSONEncoder().encode(fixture())
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["futureField"] = "drop-me"
        let bytes = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertThrowsError(try Instrument.decodeValidated(bytes)) {
            guard case ModelError.unknownField(let field) = $0 else {
                return XCTFail("Expected unknownField, got \($0)")
            }
            XCTAssertTrue(field.contains("futureField"), "Unexpected field name: \(field)")
        }
    }

    func testExtensionsPreservedVerbatim() throws {
        var value = fixture()
        value.extensions = ["x-vendor": #"{"keep":true}"#]
        let roundTripped = try Instrument.decodeValidated(JSONEncoder().encode(value))
        XCTAssertEqual(roundTripped.extensions, ["x-vendor": #"{"keep":true}"#])

        var bad = fixture()
        bad.extensions = ["x-vendor": "not-json{"]
        XCTAssertThrowsError(try bad.validate())
    }

    func testVelocityCrossfadeCurveAndGroups() throws {
        var value = fixture()
        value.zones[0].velocityCrossfade = 10
        value.zones[0].velocityCurve = "exponential"
        value.zones[0].voiceGroup = 1
        value.zones[0].releaseGroup = 2
        XCTAssertNoThrow(try value.validate())

        var badCurve = fixture()
        badCurve.zones[0].velocityCurve = "mystery"
        XCTAssertThrowsError(try badCurve.validate())

        var badFade = fixture()
        // Span is 126 (1...127); 127 exceeds it.
        badFade.zones[0].velocityCrossfade = 127
        XCTAssertThrowsError(try badFade.validate())
    }

    func testSourceHashVerification() throws {
        var value = fixture()
        let doc = Data([1, 2, 3, 4])
        // Compute expected hash with the same model helper via fingerprint path:
        // store a wrong hash first and require refusal.
        value.provenance.sourceDocument = doc
        value.provenance.sourceSHA256 = String(repeating: "b", count: 64)
        XCTAssertThrowsError(try value.validate(), "Mismatched source hash must be refused")

        // Absent hash with present bytes is unverified but not a hash mismatch.
        value.provenance.sourceSHA256 = nil
        XCTAssertNoThrow(try value.validate())
    }

    func testProcessorRangesAndSmoothing() throws {
        var value = fixture()
        value.pipeline.compressor = Processor(identifier: "comp.opto.v1",
            parameters: ["thresholdDb": -18, "ratio": 4, "attackMs": 10, "releaseMs": 200, "makeupDb": 2, "mix": 1])
        XCTAssertNoThrow(try value.validate())

        var outOfRange = fixture()
        outOfRange.pipeline.compressor = Processor(identifier: "comp.opto.v1",
            parameters: ["thresholdDb": 99, "ratio": 4])
        XCTAssertThrowsError(try outOfRange.validate())

        var badSmoothing = fixture()
        badSmoothing.pipeline.eq = Processor(identifier: "eq.8band.v1", parameters: [:], smoothingMs: .infinity)
        XCTAssertThrowsError(try badSmoothing.validate())

        var midiInAudioSlot = fixture()
        midiInAudioSlot.pipeline.effects = [Processor(identifier: "midi.arp.v1", parameters: [:]), nil, nil]
        XCTAssertThrowsError(try midiInAudioSlot.validate())
    }

    func testControllersMacrosAndFilterValidation() throws {
        var value = fixture()
        value.controllers.pitchBendSemitones = 12
        value.envelope = Envelope(attackMs: 5, decayMs: 100, sustain: 0.8, releaseMs: 200)
        value.filter = FilterSpec(minCutoffHz: 800, maxCutoffHz: 8000, resonance: 0.2)
        value.macros = [Macro(name: "Build", targets: [
            MacroTarget(processor: "bypass.v1", parameter: "depth", min: 0, max: 1)
        ])]
        // Macro references an unknown processor identifier.
        XCTAssertThrowsError(try value.validate())

        // Point the macro at a real pipeline slot identifier.
        var fixed = fixture()
        fixed.pipeline.eq = Processor(identifier: "eq.8band.v1", parameters: [:])
        fixed.macros = [Macro(name: "Build", targets: [
            MacroTarget(processor: "eq.8band.v1", parameter: "presenceGainDb", min: 0, max: 12, inverted: true)
        ])]
        XCTAssertNoThrow(try fixed.validate())

        var badBend = fixture()
        badBend.controllers.pitchBendSemitones = 99
        XCTAssertThrowsError(try badBend.validate())
    }

    func testPluginTypeConsistencyAndPlayability() throws {
        var pluginRequired = fixture()
        pluginRequired.representation = .pluginRequired
        XCTAssertThrowsError(try pluginRequired.validate(), "Plugin-required without a descriptor must be refused")
        pluginRequired.instrumentType = .plugin
        pluginRequired.plugin = PluginDescriptor(kind: "auv3", manufacturer: "Acme",
            subtype: "Keys", version: "1.0")
        XCTAssertNoThrow(try pluginRequired.validate())
        XCTAssertEqual(pluginRequired.playability(pluginInstalled: false), .requiresPlugin)
        XCTAssertEqual(pluginRequired.playability(pluginInstalled: true), .playableNative)

        var unsupported = fixture()
        unsupported.representation = .unsupported
        XCTAssertThrowsError(try unsupported.validate(), "Unsupported without a missing-feature finding must be refused")
        unsupported.findings = [Finding(feature: "Nord organ engine", disposition: "unsupported",
            explanation: "Organ modeling has no native engine; capture or the original hardware is required.")]
        XCTAssertNoThrow(try unsupported.validate())
        XCTAssertEqual(unsupported.playability(), .unplayable)

        var external = fixture()
        external.instrumentType = .externalMIDI
        external.representation = .externalMIDI
        XCTAssertNoThrow(try external.validate())
        XCTAssertEqual(external.playability(), .playableNative)
    }

    func testContentFingerprintStableAndSensitive() throws {
        let a = fixture()
        // Same content with a fresh UUID differs (identity is part of content),
        // but re-encoding the same value is stable.
        let first = try a.contentFingerprint()
        XCTAssertEqual(first.count, 64)
        XCTAssertEqual(first, try a.contentFingerprint())

        var b = a
        b.zones[0].root = 61
        XCTAssertNotEqual(first, try b.contentFingerprint())
    }
}
