import XCTest
@testable import UniversalKeysModel

final class MigrationAdapterTests: XCTestCase {
    func sampleBytes(_ seed: UInt8) -> Data {
        Data((0..<64).map { seed &+ UInt8($0) })
    }

    func slotFixture(name: String, seed: UInt8, id: UUID? = nil) -> LegacySlot {
        let bytes = sampleBytes(seed)
        return LegacySlot(id: id, name: name, gainDb: -3, transpose: 0,
                          sampleSHA256: SHA256.hex(bytes), sampleBytes: bytes)
    }

    func docFixture(version: Int, slotCount: Int = 3) -> LegacySessionDocument {
        let slots = (0..<slotCount).map { slotFixture(name: "Slot \($0 + 1)", seed: UInt8($0 + 1), id: UUID()) }
        return LegacySessionDocument(version: version, name: "Legacy Set \(version)",
            slots: slots,
            snapshots: [LegacySnapshot(name: "Verse", slotGains: [-3, -6])],
            tonic: LegacyTonic(soundName: "Pad", root: 60, gainDb: -6, lock: true))
    }

    // MARK: - Legacy matrix

    func testVersions1Through4MigrateWithPadding() throws {
        for version in 1...4 {
            let doc = docFixture(version: version)
            let bytes = try JSONEncoder().encode(doc)
            let staged = try MigrationAdapter.migrate(bytes)
            XCTAssertEqual(staged.slots.count, 15, "schema \(version): slots pad to fifteen")
            XCTAssertEqual(staged.snapshots.count, 1)
            XCTAssertEqual(staged.snapshots[0].slotGains.count, 15, "schema \(version): snapshot gains pad to fifteen")
            XCTAssertEqual(staged.library.instruments.count, 3)
            XCTAssertEqual(staged.unavailable.count, 0)
            XCTAssertEqual(staged.recovery.sourceVersion, version)
            XCTAssertEqual(staged.recovery.sourceHash, SHA256.hex(bytes))
            // Stable IDs survive the round trip.
            for (legacy, migrated) in zip(doc.slots, staged.slots.prefix(3)) {
                XCTAssertEqual(legacy.id, migrated.legacyID)
                XCTAssertFalse(migrated.generatedID)
                XCTAssertFalse(migrated.padded)
                XCTAssertNotNil(migrated.instrumentID)
            }
            XCTAssertTrue(staged.slots.suffix(12).allSatisfy(\.padded))
        }
    }

    func testUnknownFieldsPreservedVerbatim() throws {
        var doc = docFixture(version: 2)
        doc.unknownFields = ["x-vendor": #"{"keep":true}"#]
        doc.slots[0].unknownFields = ["timbre": #""warm""#]
        let staged = try MigrationAdapter.migrate(JSONEncoder().encode(doc))
        XCTAssertEqual(staged.unknownFields, ["x-vendor": #"{"keep":true}"#])
        XCTAssertTrue(staged.findings.contains(where: { $0.feature == "legacy document extensions" }))
        let firstInstrumentID = staged.slots[0].instrumentID!
        let instrument = staged.library.instruments[firstInstrumentID]!
        XCTAssertEqual(instrument.extensions["legacy.slot.timbre"], #""warm""#)
    }

    func testFutureVersionRefusedAsNewer() throws {
        for version in [5, 99] {
            var doc = docFixture(version: 4)
            doc.version = version
            // Bypass the struct gate to encode a genuinely future document.
            var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as! [String: Any]
            obj["version"] = version
            let bytes = try JSONSerialization.data(withJSONObject: obj)
            XCTAssertThrowsError(try MigrationAdapter.migrate(bytes), "schema \(version) must be refused") {
                guard case ModelError.unsupportedVersion = $0 else {
                    return XCTFail("schema \(version): expected unsupportedVersion, got \($0)")
                }
            }
        }
    }

    func testZeroVersionAndDamagedRefusedAsInvalid() throws {
        var zero = docFixture(version: 1)
        zero.version = 0
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(zero)) as! [String: Any]
        obj["version"] = 0
        XCTAssertThrowsError(try MigrationAdapter.migrate(try JSONSerialization.data(withJSONObject: obj)))

        var damaged = try JSONEncoder().encode(docFixture(version: 1))
        damaged = damaged.dropLast(20) // truncated JSON
        XCTAssertThrowsError(try MigrationAdapter.migrate(Data(damaged)))
    }

    // MARK: - Content fidelity

    func testMissingAssetBecomesUnavailableEntry() throws {
        var doc = docFixture(version: 3)
        doc.slots[1].sampleBytes = nil // hash present, bytes gone
        let staged = try MigrationAdapter.migrate(JSONEncoder().encode(doc))
        XCTAssertEqual(staged.library.instruments.count, 2)
        XCTAssertEqual(staged.unavailable.count, 1)
        XCTAssertTrue(staged.unavailable[0].reason.contains("Slot 2"))
        XCTAssertNil(staged.slots[1].instrumentID)
        XCTAssertNotNil(staged.slots[0].instrumentID)
        XCTAssertNotNil(staged.slots[2].instrumentID)
    }

    func testForgedSampleBytesRefused() throws {
        var doc = docFixture(version: 1)
        doc.slots[0].sampleBytes = sampleBytes(99) // does not match the recorded hash
        XCTAssertThrowsError(try MigrationAdapter.migrate(JSONEncoder().encode(doc)))
    }

    func testSlotWithoutAudioMigratesStructureOnly() throws {
        var doc = docFixture(version: 4, slotCount: 1)
        doc.slots[0].sampleSHA256 = nil
        doc.slots[0].sampleBytes = nil
        let staged = try MigrationAdapter.migrate(JSONEncoder().encode(doc))
        XCTAssertEqual(staged.library.instruments.count, 0)
        XCTAssertEqual(staged.unavailable.count, 1)
        XCTAssertEqual(staged.slots.count, 15)
    }

    // MARK: - Generations: stage, commit, restart, rollback, GC

    func testStageCommitRestartRoundTrip() throws {
        var store = MigrationStore()
        let bytes = try JSONEncoder().encode(docFixture(version: 1))
        let staged = try MigrationAdapter.migrate(bytes)
        let id = try store.stage(staged)
        XCTAssertEqual(try store.commit(id), .published)
        let (record, library, recovery) = try store.validatedCurrent()
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(library.instruments.count, 3)
        XCTAssertEqual(recovery.sourceHash, SHA256.hex(bytes))
    }

    func testReimportIsIdempotent() throws {
        var store = MigrationStore()
        let bytes = try JSONEncoder().encode(docFixture(version: 2))
        let first = try store.stage(MigrationAdapter.migrate(bytes))
        XCTAssertEqual(try store.commit(first), .published)
        let second = try store.stage(MigrationAdapter.migrate(bytes))
        XCTAssertEqual(first, second, "identical bytes must resolve to the existing generation")
    }

    func testCrashBeforePublicationKeepsOldAuthoritative() throws {
        var store = MigrationStore()
        let v1 = try JSONEncoder().encode(docFixture(version: 1))
        let id1 = try store.stage(MigrationAdapter.migrate(v1))
        XCTAssertEqual(try store.commit(id1), .published)

        let v2 = try JSONEncoder().encode(docFixture(version: 4))
        let id2 = try store.stage(MigrationAdapter.migrate(v2))
        XCTAssertEqual(try store.commit(id2, crashBeforePublication: true), .crashed)
        // Old generation is still current; retry publishes the staged one.
        XCTAssertEqual(try store.validatedCurrent().0.id, id1)
        XCTAssertEqual(try store.commit(id2), .published)
        XCTAssertEqual(try store.validatedCurrent().0.id, id2)
    }

    func testRollbackAndGarbageCollection() throws {
        var store = MigrationStore()
        let id1 = try store.stage(MigrationAdapter.migrate(JSONEncoder().encode(docFixture(version: 1))))
        XCTAssertEqual(try store.commit(id1), .published)
        // A second distinct document so the generation differs.
        var other = docFixture(version: 4)
        other.name = "Second night"
        let id2 = try store.stage(MigrationAdapter.migrate(JSONEncoder().encode(other)))
        XCTAssertEqual(try store.commit(id2), .published)

        try store.rollback(to: id1)
        XCTAssertEqual(try store.validatedCurrent().0.id, id1)

        // Current + protected survive; the rest is collected.
        let removed = try store.collectGarbage(protected: [id2])
        XCTAssertTrue(removed.isEmpty, "protected non-current generation must survive, got \(removed)")
        let removed2 = try store.collectGarbage()
        XCTAssertEqual(Set(removed2), [id2])
        XCTAssertEqual(try store.validatedCurrent().0.id, id1)
        XCTAssertThrowsError(try store.rollback(to: id2), "collected generation must not be selectable")
    }

    // MARK: - Tonic and snapshots

    func testTonicMapsLegacySoundToLayerOne() throws {
        let staged = try MigrationAdapter.migrate(JSONEncoder().encode(docFixture(version: 2)))
        XCTAssertEqual(staged.tonic.layers.count, 5)
        XCTAssertEqual(staged.tonic.root, 60)
        XCTAssertTrue(staged.tonic.lock)
        XCTAssertEqual(staged.tonic.layers[0].instrumentName, "Pad")
        XCTAssertTrue(staged.tonic.layers[0].enabled)
        XCTAssertTrue(staged.tonic.layers.suffix(4).allSatisfy { $0.instrumentName == nil && !$0.enabled })
    }
}
