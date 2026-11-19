import XCTest
@testable import UniversalKeysModel

final class TonicPoolTests: XCTestCase {
    func voicedPool() -> TonicPool {
        var pool = TonicPool.empty()
        for index in 0..<5 {
            pool.layers[index].instrumentID = UUID()
            pool.layers[index].enabled = true
            pool.layers[index].gainDb = -6
        }
        return pool
    }

    func libraryFor(_ pool: TonicPool) -> StagedLibrary {
        var library = StagedLibrary()
        // StagedLibrary holds Instruments keyed by UUID; the pool only needs
        // resolvable identities, so stand-ins carry the same IDs.
        for layer in pool.layers {
            guard let id = layer.instrumentID else { continue }
            let bypass = Processor(identifier: "bypass.v1", parameters: [:])
            let instrument = Instrument(version: 1, id: id, name: "Layer \(layer.index)",
                representation: .approximation,
                provenance: Provenance(source: .sample, permissionNote: "Generated fixture",
                    redistribution: "unknown"),
                assets: [], zones: [],
                pipeline: Pipeline(compressor: bypass, eq: bypass, effects: [nil, nil, nil]),
                findings: [])
            library.instruments[id] = instrument
        }
        return library
    }

    // MARK: - Pool shape

    func testEmptyPoolIsFiveSilentLayers() throws {
        let pool = TonicPool.empty()
        XCTAssertEqual(pool.layers.count, 5)
        XCTAssertEqual(pool.layers.map(\.index), [0, 1, 2, 3, 4])
        XCTAssertEqual(Set(pool.layers.map(\.id)).count, 5)
        XCTAssertTrue(pool.layers.allSatisfy { !$0.enabled && $0.instrumentID == nil })
        XCTAssertEqual(pool.layers.map(\.role), [.root, .fifth, .chordTexture, .upperOctave, .shimmer])
        XCTAssertNoThrow(try pool.validate())
    }

    func testLegacyAdoptsIntoLayerOne() throws {
        let id = UUID()
        let pool = TonicPool.fromLegacy(instrumentID: id, instrumentName: "Pad",
                                        root: 62, gainDb: -6, lock: true)
        XCTAssertEqual(pool.layers[0].instrumentID, id)
        XCTAssertTrue(pool.layers[0].enabled)
        XCTAssertEqual(pool.layers[0].gainDb, -6)
        XCTAssertEqual(pool.root, 62)
        XCTAssertTrue(pool.lock)
        XCTAssertTrue(pool.layers.suffix(4).allSatisfy { !$0.enabled && $0.instrumentID == nil })
        XCTAssertNoThrow(try pool.validate())

        let silent = TonicPool.fromLegacy(instrumentID: nil, instrumentName: nil,
                                          root: 60, gainDb: 0, lock: false)
        XCTAssertTrue(silent.layers.allSatisfy { !$0.enabled })
    }

    func testEnabledLayerWithoutInstrumentRefused() throws {
        var pool = TonicPool.empty()
        pool.layers[2].enabled = true
        XCTAssertThrowsError(try pool.validate())
    }

    // MARK: - Key changes with bounded retirement

    func testKeyChangePreparesBeforeFading() throws {
        var pool = voicedPool()
        // First change voices the new key from silence: nothing retires.
        let (keyed, retiredFirst) = try TonicPoolOps.beginKeyChange(pool, newRoot: 62)
        pool = keyed
        XCTAssertTrue(retiredFirst.isEmpty)
        XCTAssertEqual(pool.activeVoices.count, 5)
        XCTAssertTrue(pool.activeVoices.allSatisfy { $0.root == 62 })
        XCTAssertTrue(pool.retiring.isEmpty)

        // Second change retires the keyed voices with the fade budget.
        let (changed, retired) = try TonicPoolOps.beginKeyChange(pool, newRoot: 64)
        pool = changed
        XCTAssertEqual(retired.count, 5)
        XCTAssertTrue(retired.allSatisfy { $0.root == 62 })
        XCTAssertEqual(pool.retiring.count, 5)
        XCTAssertTrue(pool.retiring.allSatisfy { $0.remainingMs == pool.fadeMs })
        XCTAssertTrue(pool.activeVoices.allSatisfy { $0.root == 64 })

        // Half the fade elapses: tails survive; the rest drops them.
        let (mid, droppedMid) = try TonicPoolOps.tickRetirement(pool, elapsedMs: pool.fadeMs / 2)
        XCTAssertTrue(droppedMid.isEmpty)
        XCTAssertEqual(mid.retiring.count, 5)
        let (done, dropped) = try TonicPoolOps.tickRetirement(mid, elapsedMs: pool.fadeMs)
        XCTAssertEqual(dropped.count, 5)
        XCTAssertTrue(done.retiring.isEmpty)
        XCTAssertEqual(done.activeVoices.count, 5, "active voices are untouched by tail retirement")
    }

    func testRetirementCannotGrowWithoutBound() throws {
        var pool = voicedPool()
        pool = try TonicPoolOps.beginKeyChange(pool, newRoot: 61).pool
        pool = try TonicPoolOps.beginKeyChange(pool, newRoot: 62).pool
        pool = try TonicPoolOps.beginKeyChange(pool, newRoot: 63).pool
        XCTAssertEqual(pool.retiring.count, 10)
        // A fourth overlapping change would exceed the bounded generations.
        XCTAssertThrowsError(try TonicPoolOps.beginKeyChange(pool, newRoot: 64)) {
            guard case ModelError.quotaExceeded = $0 else {
                return XCTFail("expected quotaExceeded, got \($0)")
            }
        }
        // Draining tails makes room again.
        let (drained, _) = try TonicPoolOps.tickRetirement(pool, elapsedMs: pool.fadeMs)
        XCTAssertNoThrow(try TonicPoolOps.beginKeyChange(drained, newRoot: 64))
    }

    // MARK: - Snapshots, recall, Panic

    func testSnapshotRespectsLock() throws {
        let pool = voicedPool()
        let snapshot = TonicPoolOps.captureSnapshot(pool)
        XCTAssertEqual(snapshot.layers.count, 5)

        var other = voicedPool()
        other.layers[0].enabled = false
        let (kept, keptRecall) = try TonicPoolOps.applySnapshot(other, snapshot, snapshotLocked: true)
        XCTAssertEqual(keptRecall, .keptLive)
        XCTAssertFalse(kept.layers[0].enabled)

        let (adopted, adoptedRecall) = try TonicPoolOps.applySnapshot(other, snapshot, snapshotLocked: false)
        XCTAssertEqual(adoptedRecall, .adopted)
        XCTAssertTrue(adopted.layers[0].enabled)
        XCTAssertEqual(adopted.layers[0].gainDb, -6)

        // A snapshot cannot voice a layer that has no instrument.
        var badLayers = snapshot.layers
        badLayers[1] = TonicSnapshot.TonicSnapshotLayer(enabled: true, gainDb: 0)
        let bad = TonicSnapshot(root: 60, tonality: .major, layers: badLayers, masterGainDb: 0)
        XCTAssertThrowsError(try TonicPoolOps.applySnapshot(TonicPool.empty(), bad, snapshotLocked: false))
    }

    func testPatchRecallRespectsLockAndAbsence() throws {
        let live = voicedPool()
        let saved = TonicPool.fromLegacy(instrumentID: UUID(), instrumentName: "Pad",
                                         root: 65, gainDb: -3, lock: false)
        let (kept, keptRecall) = try TonicPoolOps.applyPatchRecall(live, saved: saved, patchLocked: true)
        XCTAssertEqual(keptRecall, .keptLive)
        XCTAssertEqual(kept.root, live.root)

        let (continued, continuedRecall) = try TonicPoolOps.applyPatchRecall(live, saved: nil, patchLocked: false)
        XCTAssertEqual(continuedRecall, .keptLive, "an unlocked patch with no saved pad continues the live pool")
        XCTAssertEqual(continued.root, live.root)

        let (adopted, adoptedRecall) = try TonicPoolOps.applyPatchRecall(live, saved: saved, patchLocked: false)
        XCTAssertEqual(adoptedRecall, .adopted)
        XCTAssertEqual(adopted.root, 65)
    }

    func testPanicReleasesWithoutSaving() throws {
        var pool = voicedPool()
        pool = try TonicPoolOps.beginKeyChange(pool, newRoot: 62).pool
        pool = try TonicPoolOps.beginKeyChange(pool, newRoot: 64).pool
        XCTAssertFalse(pool.activeVoices.isEmpty)
        XCTAssertFalse(pool.retiring.isEmpty)

        let (silent, released) = TonicPoolOps.panic(pool)
        XCTAssertEqual(released.count, 10)
        XCTAssertTrue(silent.activeVoices.isEmpty)
        XCTAssertTrue(silent.retiring.isEmpty)
        // Layers, root and lock are untouched: Panic releases voices, and
        // there is no saved session parameter to rewrite.
        XCTAssertEqual(silent.layers.count, 5)
        XCTAssertEqual(silent.root, 64)
        XCTAssertNoThrow(try silent.validate())
    }

    // MARK: - Admission budget

    func testBudgetRequiresResolvableInstruments() throws {
        let pool = voicedPool()
        XCTAssertThrowsError(try TonicPoolOps.validateAgainstLibrary(pool, library: StagedLibrary()),
                              "enabled layers must resolve in the library") {
            guard case ModelError.invalid = $0 else {
                return XCTFail("expected invalid, got \($0)")
            }
        }
        // Voice the pool so the budget counts real voices: 5 active.
        let voiced = try TonicPoolOps.beginKeyChange(pool, newRoot: 62).pool
        XCTAssertNoThrow(try TonicPoolOps.validateAgainstLibrary(voiced, library: libraryFor(voiced)))
        XCTAssertThrowsError(try TonicPoolOps.validateAgainstLibrary(voiced, library: libraryFor(voiced), rackVoices: 31),
                              "five tonic voices plus the rack share the device budget") {
            guard case ModelError.quotaExceeded = $0 else {
                return XCTFail("expected quotaExceeded, got \($0)")
            }
        }
    }

    func testStrictDecodingRejectsUnknownFields() throws {
        let pool = voicedPool()
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pool)) as! [String: Any]
        obj["futureField"] = "drop-me"
        XCTAssertThrowsError(try TonicPool.decodeValidated(JSONSerialization.data(withJSONObject: obj)))
    }
}
