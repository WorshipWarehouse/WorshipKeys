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
        pluginRequired.assets = []; pluginRequired.zones = []
        XCTAssertNoThrow(try pluginRequired.validate())
        XCTAssertEqual(pluginRequired.playability(), .requiresPlugin)
        XCTAssertEqual(pluginRequired.playability(in: PlaybackContext(plugins: [pluginRequired.plugin!.identity])), .playablePlugin)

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
        external.assets = []; external.zones = []
        XCTAssertNoThrow(try external.validate())
        external.assets = []; external.zones = []
        XCTAssertEqual(external.playability(), .requiresExternalMIDI)
        XCTAssertEqual(external.playability(in: PlaybackContext(externalMIDIDestinationAvailable: true)), .playableExternalMIDI)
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

extension InstrumentTests {
    private func mutate(_ value: Instrument, _ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testUnknownFieldsAreRejectedAtEveryStructuredBoundary() throws {
        let mutations: [(inout [String: Any]) -> Void] = [
            { $0["unknown"] = 1 },
            { var a = $0["assets"] as! [[String: Any]]; a[0]["unknown"] = 1; $0["assets"] = a },
            { var a = $0["zones"] as! [[String: Any]]; a[0]["unknown"] = 1; $0["zones"] = a },
            { var a = $0["pipeline"] as! [String: Any]; a["unknown"] = 1; $0["pipeline"] = a },
            { var a = $0["pipeline"] as! [String: Any]; var b = a["eq"] as! [String: Any]; b["unknown"] = 1; a["eq"] = b; $0["pipeline"] = a },
            { var a = $0["controllers"] as! [String: Any]; a["unknown"] = 1; $0["controllers"] = a },
            { var a = $0["envelope"] as! [String: Any]; a["unknown"] = 1; $0["envelope"] = a },
            { var a = $0["filter"] as! [String: Any]; a["unknown"] = 1; $0["filter"] = a },
            { var a = $0["provenance"] as! [String: Any]; a["unknown"] = 1; $0["provenance"] = a },
        ]
        for change in mutations {
            XCTAssertThrowsError(try Instrument.decodeValidated(mutate(fixture(), change))) {
                guard case ModelError.unknownField = $0 else { return XCTFail("Unexpected refusal: \($0)") }
            }
        }
        var value = fixture()
        value.plugin = PluginDescriptor(kind: "macAU", manufacturer: "Acme", subtype: "Keys", version: "1")
        value.instrumentType = .plugin; value.representation = .pluginRequired
        value.assets = []; value.zones = []
        XCTAssertThrowsError(try Instrument.decodeValidated(mutate(value) {
            var plugin = $0["plugin"] as! [String: Any]; plugin["unknown"] = 1; $0["plugin"] = plugin
        }))
    }

    func testDuplicateKeysIncludingEscapedNamesAndExcessiveNestingAreRefused() throws {
        for text in [#"{"version":1,"version":2}"#, #"{"version":2,"\u0076ersion":1}"#,
                     #"{"version":1,"nested":{"a":1,"a":2}}"#,
                     String(repeating: "[", count: 66) + "0" + String(repeating: "]", count: 66)] {
            XCTAssertThrowsError(try JSONAdmission.validate(Data(text.utf8)))
        }
        XCTAssertNoThrow(try JSONAdmission.validate(Data(#"{"a":"escaped \" quote","b":[1,{"a":2}]}"#.utf8)))
        XCTAssertThrowsError(try Instrument.decodeValidated(Data(repeating: 32, count: 16 * 1024 * 1024 + 1)))
    }

    func testKeyCrossfadeAndFrameBoundaryExtremesDoNotTrap() throws {
        var value = fixture()
        value.zones[0].keyCrossfade = 127
        XCTAssertNoThrow(try value.validate())
        value.zones[0].low = 60; value.zones[0].high = 60
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.zones[0].low = Int.max
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.zones[0].velocityLow = Int.min
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.assets[0].byteCount = 0
        XCTAssertThrowsError(try value.validate())
    }

    func testSourceIntegrityUsesIndependentSHA256Vectors() throws {
        var value = fixture()
        value.provenance.sourceDocument = Data("abc".utf8)
        value.provenance.sourceSHA256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertNoThrow(try value.validate())
        value.provenance.sourceDocument = Data()
        value.provenance.sourceSHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertNoThrow(try value.validate())
        value.provenance.sourceDocument = Data("abcd".utf8)
        XCTAssertThrowsError(try value.validate())
    }

    func testMacroSlotsAreUnambiguousAndRespectParameterBounds() throws {
        var value = fixture()
        let chorus = Processor(identifier: "chorus.v1", parameters: ["depth": 0.5])
        value.pipeline.effects = [chorus, chorus, nil]
        value.macros = [Macro(name: "Build", targets: [MacroTarget(processor: "chorus.v1", parameter: "depth", min: 0, max: 1)])]
        XCTAssertThrowsError(try value.validate(), "Same-family effects require a slot identity")
        value.macros[0].targets[0].slot = "fx2"
        XCTAssertNoThrow(try value.validate())
        value.macros[0].targets[0].parameter = "missing"
        XCTAssertThrowsError(try value.validate())
        value = fixture()
        value.pipeline.compressor = Processor(identifier: "comp.clean.v1", parameters: ["ratio": 2])
        value.macros = [Macro(name: "Build", targets: [MacroTarget(processor: "comp.clean.v1", parameter: "ratio", min: 1, max: 200, slot: "compressor")])]
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.pipeline.eq = Processor(identifier: "midi.arp.v1", parameters: [:])
        XCTAssertThrowsError(try value.validate())
    }

    func testUnknownCapabilitiesAndProcessorsArePreservedButUnavailable() throws {
        var value = fixture()
        value.requiredCapabilities = ["vendor.filter.v2"]
        value.pipeline.effects = [Processor(identifier: "vendor.effect", parameters: ["opaque": 42], version: "7"), nil, nil]
        let decoded = try Instrument.decodeValidated(value.encodedValidated())
        XCTAssertEqual(decoded, value)
        var context = PlaybackContext(verifiedAssets: [value.assets[0].sha256], nativeEngines: ["multisampler.v1"])
        XCTAssertEqual(value.playability(in: context), .requiresCapabilities)
        context.capabilities = ["vendor.filter.v2"]
        XCTAssertEqual(value.playability(in: context), .requiresCapabilities)
        context.processors = [ProcessorIdentity(identifier: "vendor.effect", version: "7")]
        XCTAssertEqual(value.playability(in: context), .playableNative)
        value.requiredCapabilities.append("vendor.filter.v2")
        XCTAssertThrowsError(try value.validate())
    }

    func testAssetsEngineAndEssentialOmissionsCannotBeAssumedPlayable() throws {
        var value = fixture()
        XCTAssertEqual(value.playability(), .requiresAssets)
        var context = PlaybackContext(verifiedAssets: [value.assets[0].sha256])
        XCTAssertEqual(value.playability(in: context), .requiresCapabilities)
        context.nativeEngines = ["multisampler.v1"]
        XCTAssertEqual(value.playability(in: context), .playableNative)
        value.findings = [Finding(feature: "Organ", disposition: "missing", explanation: "No engine")]
        XCTAssertEqual(value.playability(in: context), .unplayable)
        value.representation = .nativeVerified
        value.findings[0].evidence = "a link is not proof of implemented behavior"
        XCTAssertThrowsError(try value.validate())
        value = fixture(); value.instrumentType = .synthesizer
        XCTAssertThrowsError(try value.validate())
        value.nativeEngine = "vendor.synth.v1"
        XCTAssertEqual(value.playability(in: context), .requiresCapabilities)
    }

    func testPluginIdentityStateAndCapabilitiesAreResolvedExactly() throws {
        var value = fixture(); value.assets = []; value.zones = []
        value.instrumentType = .plugin; value.representation = .pluginRequired
        value.plugin = PluginDescriptor(kind: "macAU", manufacturer: "Acme", subtype: "Keys", version: "2", stateBlobSHA256: String(repeating: "b", count: 64), capabilities: ["macAU"])
        var context = PlaybackContext(capabilities: ["macAU"])
        XCTAssertEqual(value.playability(in: context), .requiresPlugin)
        var wrong = value.plugin!.identity; wrong.version = "1"; context.plugins = [wrong]
        XCTAssertEqual(value.playability(in: context), .requiresPlugin)
        context.plugins = [value.plugin!.identity]
        XCTAssertEqual(value.playability(in: context), .requiresAssets)
        context.verifiedPluginStates = [value.plugin!.stateBlobSHA256!]
        XCTAssertEqual(value.playability(in: context), .playablePlugin)
        value.plugin!.manufacturer = "a display name"
        XCTAssertThrowsError(try value.validate())
    }

    func testOpaqueExtensionsAndSourceBytesSurviveValidatedEncoding() throws {
        var value = fixture()
        value.extensions = ["vendor.opaque": " \n{ \"n\":1.00, \"s\":\"a/b\" }\n", "scalar": "42"]
        let bytes = try value.encodedValidated()
        let decoded = try Instrument.decodeValidated(bytes)
        XCTAssertEqual(decoded.extensions, value.extensions)
        XCTAssertEqual(decoded.provenance.sourceDocument, value.provenance.sourceDocument)
        XCTAssertEqual(try decoded.contentFingerprint(), try value.contentFingerprint())
        value.extensions["bad"] = #"{"a":1,"a":2}"#
        XCTAssertThrowsError(try value.validate())
    }
}

extension InstrumentTests {
    func testDeclaredUnitsAndKnownParameterNamesCannotBypassValidation() throws {
        var value = fixture()
        value.pipeline.compressor = Processor(identifier: "comp.clean.v1", parameters: ["attackMs": 5], units: ["attackMs": "Hz"])
        XCTAssertThrowsError(try value.validate())
        value.pipeline.compressor.units = ["attackMs": "ms"]
        XCTAssertNoThrow(try value.validate())
        value.pipeline.compressor.parameters = ["attackTypoMs": 5]
        value.pipeline.compressor.units = [:]
        XCTAssertThrowsError(try value.validate())
    }

    func testFingerprintRejectsInvalidModelsAndTracksSeparateSourceRevisions() throws {
        var a = fixture()
        a.provenance.sourceRevision = "original-1"
        a.provenance.convertedRevision = "conversion-1"
        let fingerprint = try a.contentFingerprint()
        a.provenance.convertedRevision = "conversion-2"
        XCTAssertEqual(a.provenance.sourceRevision, "original-1")
        XCTAssertNotEqual(fingerprint, try a.contentFingerprint())
        a.pipeline.effects = []
        XCTAssertThrowsError(try a.contentFingerprint())
        XCTAssertThrowsError(try a.encodedValidated())
    }
}

extension InstrumentTests {
    func testExternalMIDIAndPluginCannotClaimNativeZoneOrAudioBehavior() throws {
        var value = fixture(); value.instrumentType = .externalMIDI; value.representation = .externalMIDI
        XCTAssertThrowsError(try value.validate())
        value.assets = []; value.zones = []
        XCTAssertNoThrow(try value.validate())
        value.pipeline.effects[0] = Processor(identifier: "chorus.v1", parameters: ["depth": 0.5])
        XCTAssertThrowsError(try value.validate(), "MIDI-only output cannot apply an audio effect")
        value.pipeline.effects[0]?.bypass = true
        XCTAssertNoThrow(try value.validate())
        value.findings = [Finding(feature: "Capture", disposition: "requiresCapture", explanation: "Required behavior not captured")]
        XCTAssertEqual(value.playability(in: PlaybackContext(externalMIDIDestinationAvailable: true)), .requiresCapture)
    }
}

extension InstrumentTests {
    func testUnknownMacroFindingAndEffectFieldsCannotBeLost() throws {
        var value = fixture()
        value.pipeline.eq = Processor(identifier: "eq.8band.v1", parameters: ["presenceGainDb": 0])
        value.pipeline.midiEffect = Processor(identifier: "midi.octave.v1", parameters: ["shift": 1])
        value.pipeline.effects[0] = Processor(identifier: "chorus.v1", parameters: ["depth": 0.5])
        value.macros = [Macro(name: "Build", targets: [MacroTarget(processor: "eq.8band.v1", parameter: "presenceGainDb", min: 0, max: 12, slot: "eq")])]
        value.findings = [Finding(feature: "Source", disposition: "supported", explanation: "Synthetic mapping")]
        try value.validate()
        let changes: [(inout [String: Any]) -> Void] = [
            { var a = $0["macros"] as! [[String: Any]]; a[0]["unknown"] = 1; $0["macros"] = a },
            { var a = $0["macros"] as! [[String: Any]]; var b = a[0]["targets"] as! [[String: Any]]; b[0]["unknown"] = 1; a[0]["targets"] = b; $0["macros"] = a },
            { var a = $0["findings"] as! [[String: Any]]; a[0]["unknown"] = 1; $0["findings"] = a },
            { var a = $0["pipeline"] as! [String: Any]; var b = a["midiEffect"] as! [String: Any]; b["unknown"] = 1; a["midiEffect"] = b; $0["pipeline"] = a },
            { var a = $0["pipeline"] as! [String: Any]; var b = a["effects"] as! [Any]; var c = b[0] as! [String: Any]; c["unknown"] = 1; b[0] = c; a["effects"] = b; $0["pipeline"] = a },
        ]
        for change in changes {
            XCTAssertThrowsError(try Instrument.decodeValidated(mutate(value, change))) {
                guard case ModelError.unknownField = $0 else { return XCTFail("Unexpected refusal: \($0)") }
            }
        }
    }
}

extension InstrumentTests {
    func testUnsupportedDependenciesRemainRepresentableWithoutPretendCapture() throws {
        var value = fixture(); value.assets = []; value.zones = []
        value.instrumentType = .plugin; value.representation = .unsupported
        value.findings = [Finding(feature: "Unknown plugin", disposition: "missing", explanation: "Identity cannot be reconstructed")]
        XCTAssertNoThrow(try value.validate())
        XCTAssertEqual(value.playability(), .unplayable)
        value.instrumentType = .externalMIDI
        XCTAssertNoThrow(try value.validate())
        value = fixture(); value.representation = .captured; value.instrumentType = .synthesizer
        value.nativeEngine = "synth.v1"
        XCTAssertThrowsError(try value.validate(), "Captured audio cannot silently become a live synthesizer")
    }
}
