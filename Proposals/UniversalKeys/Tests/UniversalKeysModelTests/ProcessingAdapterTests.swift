import XCTest
@testable import UniversalKeysModel

final class ProcessingAdapterTests: XCTestCase {
    func bypassPipeline() -> Pipeline {
        let bypass = Processor(identifier: "bypass.v1", parameters: [:])
        return Pipeline(compressor: bypass, eq: bypass, effects: [nil, nil, nil])
    }

    // MARK: - Saved-order compatibility

    func testCanonicalOrderPassesThrough() throws {
        let normalized = try ProcessingOrderCompat.normalize(ProcessingAdapter.canonicalStages)
        XCTAssertEqual(normalized.outcome, .canonical)
        XCTAssertEqual(normalized.stages, ProcessingAdapter.canonicalStages)
        XCTAssertTrue(normalized.findings.isEmpty)
    }

    func testLegacyCompAfterEQNormalizesWithFinding() throws {
        let normalized = try ProcessingOrderCompat.normalize(ProcessingAdapter.legacyCompAfterEQSStages)
        XCTAssertEqual(normalized.outcome, .normalizedFromLegacy)
        XCTAssertEqual(normalized.stages, ProcessingAdapter.canonicalStages)
        XCTAssertEqual(normalized.findings.count, 1)
        XCTAssertEqual(normalized.findings[0].disposition, "approximated")
        XCTAssertTrue(normalized.findings[0].explanation.contains("compressor after the EQ"))
    }

    func testUnknownAndEmptyOrdersRefused() throws {
        // Swapping two distant stages produces an order that matches neither
        // the canonical nor the known legacy variant.
        var unknown = ProcessingAdapter.canonicalStages
        unknown.swapAt(2, 8)
        XCTAssertThrowsError(try ProcessingOrderCompat.normalize(unknown))
        XCTAssertThrowsError(try ProcessingOrderCompat.normalize([]))
        XCTAssertThrowsError(try ProcessingOrderCompat.normalize(["compressor", "eq"]))
        // Sanity: the two known orders are distinct stage sets in order.
        XCTAssertNotEqual(ProcessingAdapter.canonicalStages, ProcessingAdapter.legacyCompAfterEQSStages)
    }

    // MARK: - Endpoint ownership

    func testSamplerEndpointOwnsShaping() throws {
        let findings = try EndpointValidation.validate(pipeline: bypassPipeline(),
            envelope: Envelope(), filter: FilterSpec(),
            instrumentType: .multisampler, representation: .approximation, plugin: nil)
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(EndpointValidation.endpointKind(instrumentType: .multisampler, representation: .approximation), .sampler)

        let plugin = PluginDescriptor(kind: "auv3", manufacturer: "Acme", subtype: "Keys", version: "1.0")
        XCTAssertThrowsError(try EndpointValidation.validate(pipeline: bypassPipeline(),
            envelope: Envelope(), filter: FilterSpec(),
            instrumentType: .multisampler, representation: .approximation, plugin: plugin))
        XCTAssertThrowsError(try EndpointValidation.validate(pipeline: bypassPipeline(),
            envelope: Envelope(), filter: FilterSpec(),
            instrumentType: .multisampler, representation: .pluginRequired, plugin: nil))
    }

    func testAudioUnitEndpointKeepsPluginOpaque() throws {
        let plugin = PluginDescriptor(kind: "auv3", manufacturer: "Acme", subtype: "Keys", version: "1.0")
        let findings = try EndpointValidation.validate(pipeline: bypassPipeline(),
            envelope: Envelope(), filter: FilterSpec(minCutoffHz: 800, maxCutoffHz: 8000, resonance: 0.2),
            instrumentType: .plugin, representation: .pluginRequired, plugin: plugin)
        XCTAssertEqual(findings.count, 1)
        XCTAssertTrue(findings[0].explanation.contains("Acme Keys"))
        XCTAssertEqual(EndpointValidation.endpointKind(instrumentType: .plugin, representation: .pluginRequired), .audioUnit)

        // A file storing shaped native envelope values over a plug-in claims
        // processing it does not perform.
        XCTAssertThrowsError(try EndpointValidation.validate(pipeline: bypassPipeline(),
            envelope: Envelope(attackMs: 50, decayMs: 100, sustain: 0.5, releaseMs: 300),
            filter: FilterSpec(), instrumentType: .plugin,
            representation: .pluginRequired, plugin: plugin))
        // No descriptor, no AU endpoint.
        XCTAssertThrowsError(try EndpointValidation.validate(pipeline: bypassPipeline(),
            envelope: Envelope(), filter: FilterSpec(),
            instrumentType: .plugin, representation: .pluginRequired, plugin: nil))
    }

    func testExternalMIDIEndpointStaysSilent() throws {
        let findings = try EndpointValidation.validate(pipeline: bypassPipeline(),
            envelope: Envelope(), filter: FilterSpec(),
            instrumentType: .externalMIDI, representation: .externalMIDI, plugin: nil)
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(EndpointValidation.endpointKind(instrumentType: .externalMIDI, representation: .externalMIDI), .externalMIDI)

        var active = bypassPipeline()
        active.compressor = Processor(identifier: "comp.opto.v1",
            parameters: ["thresholdDb": -18, "ratio": 4, "attackMs": 10, "releaseMs": 200, "makeupDb": 0, "mix": 1])
        XCTAssertThrowsError(try EndpointValidation.validate(pipeline: active,
            envelope: Envelope(), filter: FilterSpec(),
            instrumentType: .externalMIDI, representation: .externalMIDI, plugin: nil))
    }

    // MARK: - Shaping retention (#112)

    func testShapingFieldsRetainedVerbatim() throws {
        let map = ShapingAdapter.map([
            ShapingInput(key: "Channel_filterCutoff", archivedValue: "2754"),
            ShapingInput(key: "Channel_attackTime", archivedValue: "0.010"),
            ShapingInput(key: "Channel_name", archivedValue: "Piano"),
            ShapingInput(key: "Channel_filterSustainPedal", archivedValue: "64"),
        ])
        XCTAssertEqual(map.retained["Channel_filterCutoff"], "2754")
        XCTAssertEqual(map.retained["Channel_attackTime"], "0.010")
        XCTAssertNil(map.retained["Channel_name"], "non-shaping keys are ignored, not stored")
        XCTAssertNil(map.retained["Channel_filterSustainPedal"], "already-translated keys are not re-reported")
        XCTAssertEqual(map.findings.count, 2)
        XCTAssertTrue(map.skipped.isEmpty)
    }

    func testShapingBoundsKeepOneHostileDocumentFromBlockingImport() throws {
        // Overlong key reported by length and skipped.
        let longKey = String(repeating: "k", count: 200)
        var fields = [ShapingInput(key: longKey, archivedValue: "1"),
                      ShapingInput(key: "Channel_attackA", archivedValue: String(repeating: "v", count: 500))]
        // Fill past the retained cap with distinct shaping keys.
        for i in 0..<40 {
            fields.append(ShapingInput(key: "Channel_attack\(i)", archivedValue: "\(i)"))
        }
        let map = ShapingAdapter.map(fields)
        XCTAssertEqual(map.retained.count, ShapingAdapter.maxRetained)
        XCTAssertTrue(map.skipped.contains(where: { $0.contains("length") }))
        XCTAssertTrue(map.skipped.contains(where: { $0.contains("exceeds") }))
        XCTAssertTrue(map.skipped.contains(where: { $0.contains("retained-field limit") }))
    }

    // MARK: - Slot selection

    func testSlotBudgetKeepsTopThreeStably() throws {
        func effect(_ name: String, importance: Int) -> SourceEffectCandidate {
            SourceEffectCandidate(name: name, importance: importance,
                processor: Processor(identifier: "fx.\(name).v1", parameters: [:]),
                requiresPlugin: nil)
        }
        let selection = try EffectSlotSelector.select([
            effect("a", importance: 10), effect("b", importance: 90),
            effect("c", importance: 50), effect("d", importance: 90),
            effect("e", importance: 1),
        ])
        XCTAssertEqual(selection.slots.count, 3)
        // Importance wins; ties keep file order (b before d).
        XCTAssertEqual(selection.slots.map { $0?.identifier },
                       ["fx.b.v1", "fx.d.v1", "fx.c.v1"])
        XCTAssertEqual(selection.omitted.count, 2)
        XCTAssertTrue(selection.omitted.allSatisfy { $0.disposition == "unsupported" })
    }

    func testUntranslatableEffectsBecomeExplicitOmissions() throws {
        let selection = try EffectSlotSelector.select([
            SourceEffectCandidate(name: "LA-2A", importance: 99, processor: nil,
                requiresPlugin: "VintageLeveler AU"),
            SourceEffectCandidate(name: "Mystery", importance: 1, processor: nil, requiresPlugin: nil),
            SourceEffectCandidate(name: "Chorus", importance: 10,
                processor: Processor(identifier: "fx.chorus.v1", parameters: [:]), requiresPlugin: nil),
        ])
        XCTAssertEqual(selection.slots.compactMap { $0?.identifier }, ["fx.chorus.v1"])
        XCTAssertEqual(selection.slots.count, 3)
        XCTAssertTrue(selection.omitted.contains(where: {
            $0.feature == "LA-2A" && $0.disposition == "requiresPlugin" }))
        XCTAssertTrue(selection.omitted.contains(where: {
            $0.feature == "Mystery" && $0.disposition == "missing" }))
    }
}
