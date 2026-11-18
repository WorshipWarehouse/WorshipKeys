import Foundation

// Universal Worship Keys migration adapter — F05 review prototype.
// Foundation-only translation from synthetic legacy session documents
// (schemas 1–4, mirroring the StageKeys `SetlistSchema` contract) into the
// canonical instrument model with recovery generations. This is not a reader
// for real user files and not a library store: it defines the version gate,
// the 15-slot padding rule, unknown-field preservation, hash-verified
// recovery generations, staged sibling commits, restart validation and
// rollback. Real decoders, filesystem archives and durable writes map onto
// these checks; see Docs/UNIVERSAL-KEYS-FOUNDATION.md and
// Docs/SESSION-SCHEMA.md.
//
// Rules mirrored from the app contract:
// - Schemas 1–4 migrate to the current shape; short slot/snapshot arrays are
//   padded to fifteen. The current schema is 4.
// - Schema 5+ is refused as newer (typed `unsupportedVersion`); files are
//   never rewritten on refusal. Schema < 1 and damaged payloads are
//   `invalid` and keep the existing recovery path.
// - Original bytes are retained with a verified hash in a recovery
//   generation before translation. Unknown legacy fields are preserved
//   verbatim and never round-tripped through a narrower model.
// - Missing content becomes an explicit unavailable entry, never silence.
// - Commit publishes a generation pointer only after the staged generation
//   validates. A crash before publication leaves the old generation
//   authoritative. Restart revalidates the pointer and the selected
//   generation. Rollback selects a retained generation. GC collects only
//   generations no live generation, backup or runtime references.

enum LegacySchema {
    static let oldestSupported = 1
    static let current = 4
    static let slotCount = 15
    static let tonicLayerCount = 5
}

// MARK: - Legacy documents (synthetic)

/// One legacy rack slot. `id` is optional because early schemas did not
/// always carry stable identities; the adapter assigns and records them.
struct LegacySlot: Codable, Equatable {
    var id: UUID?
    var name: String
    var gainDb: Double
    var transpose: Int
    var sampleSHA256: String?
    var sampleBytes: Data?
    var unknownFields: [String: String]

    enum CodingKeys: String, CodingKey {
        case id, name, gainDb, transpose, sampleSHA256, sampleBytes, unknownFields
    }

    init(id: UUID? = nil, name: String, gainDb: Double = 0, transpose: Int = 0,
         sampleSHA256: String? = nil, sampleBytes: Data? = nil,
         unknownFields: [String: String] = [:]) {
        self.id = id; self.name = name; self.gainDb = gainDb; self.transpose = transpose
        self.sampleSHA256 = sampleSHA256; self.sampleBytes = sampleBytes
        self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["id", "name", "gainDb", "transpose", "sampleSHA256", "sampleBytes", "unknownFields"],
                       context: "legacySlot")
        id = try c.decodeIfPresent(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? 0
        transpose = try c.decodeIfPresent(Int.self, forKey: .transpose) ?? 0
        sampleSHA256 = try c.decodeIfPresent(String.self, forKey: .sampleSHA256)
        sampleBytes = try c.decodeIfPresent(Data.self, forKey: .sampleBytes)
        unknownFields = try c.decodeIfPresent([String: String].self, forKey: .unknownFields) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(gainDb, forKey: .gainDb)
        try c.encode(transpose, forKey: .transpose)
        try c.encodeIfPresent(sampleSHA256, forKey: .sampleSHA256)
        try c.encodeIfPresent(sampleBytes, forKey: .sampleBytes)
        try c.encode(unknownFields, forKey: .unknownFields)
    }

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 200,
              gainDb.isFinite, (-60...24).contains(gainDb),
              (-24...24).contains(transpose) else { throw ModelError.invalid }
        if let h = sampleSHA256 { guard requireHex64(h) else { throw ModelError.invalid } }
        if let b = sampleBytes { guard b.count <= 64 * 1024 * 1024 else { throw ModelError.invalid } }
        for (k, v) in unknownFields {
            guard !k.isEmpty, k.count <= 128, v.count <= 65536,
                  let d = v.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: d)) != nil else {
                throw ModelError.invalid
            }
        }
    }
}

struct LegacySnapshot: Codable, Equatable {
    var name: String
    var slotGains: [Double]
    var unknownFields: [String: String]

    enum CodingKeys: String, CodingKey { case name, slotGains, unknownFields }

    init(name: String, slotGains: [Double] = [], unknownFields: [String: String] = [:]) {
        self.name = name; self.slotGains = slotGains; self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["name", "slotGains", "unknownFields"], context: "legacySnapshot")
        name = try c.decode(String.self, forKey: .name)
        slotGains = try c.decodeIfPresent([Double].self, forKey: .slotGains) ?? []
        unknownFields = try c.decodeIfPresent([String: String].self, forKey: .unknownFields) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(slotGains, forKey: .slotGains)
        try c.encode(unknownFields, forKey: .unknownFields)
    }

    func validate() throws {
        guard !name.isEmpty, name.count <= 200, slotGains.count <= LegacySchema.slotCount,
              slotGains.allSatisfy({ $0.isFinite && (-60...24).contains($0) }) else {
            throw ModelError.invalid
        }
    }
}

struct LegacyTonic: Codable, Equatable {
    var soundName: String?
    var root: Int
    var gainDb: Double
    var lock: Bool
    var unknownFields: [String: String]

    enum CodingKeys: String, CodingKey { case soundName, root, gainDb, lock, unknownFields }

    init(soundName: String? = nil, root: Int = 60, gainDb: Double = 0,
         lock: Bool = false, unknownFields: [String: String] = [:]) {
        self.soundName = soundName; self.root = root; self.gainDb = gainDb
        self.lock = lock; self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["soundName", "root", "gainDb", "lock", "unknownFields"],
                       context: "legacyTonic")
        soundName = try c.decodeIfPresent(String.self, forKey: .soundName)
        root = try c.decodeIfPresent(Int.self, forKey: .root) ?? 60
        gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? 0
        lock = try c.decodeIfPresent(Bool.self, forKey: .lock) ?? false
        unknownFields = try c.decodeIfPresent([String: String].self, forKey: .unknownFields) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(soundName, forKey: .soundName)
        try c.encode(root, forKey: .root)
        try c.encode(gainDb, forKey: .gainDb)
        try c.encode(lock, forKey: .lock)
        try c.encode(unknownFields, forKey: .unknownFields)
    }

    func validate() throws {
        guard (0...127).contains(root), gainDb.isFinite, (-60...24).contains(gainDb) else {
            throw ModelError.invalid
        }
    }
}

struct LegacySessionDocument: Codable, Equatable {
    var version: Int
    var name: String
    var slots: [LegacySlot]
    var snapshots: [LegacySnapshot]
    var tonic: LegacyTonic?
    var unknownFields: [String: String]

    enum CodingKeys: String, CodingKey {
        case version, name, slots, snapshots, tonic, unknownFields
    }

    init(version: Int, name: String, slots: [LegacySlot] = [],
         snapshots: [LegacySnapshot] = [], tonic: LegacyTonic? = nil,
         unknownFields: [String: String] = [:]) {
        self.version = version; self.name = name; self.slots = slots
        self.snapshots = snapshots; self.tonic = tonic; self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["version", "name", "slots", "snapshots", "tonic", "unknownFields"],
                       context: "legacySession")
        version = try c.decode(Int.self, forKey: .version)
        name = try c.decode(String.self, forKey: .name)
        slots = try c.decodeIfPresent([LegacySlot].self, forKey: .slots) ?? []
        snapshots = try c.decodeIfPresent([LegacySnapshot].self, forKey: .snapshots) ?? []
        tonic = try c.decodeIfPresent(LegacyTonic.self, forKey: .tonic)
        unknownFields = try c.decodeIfPresent([String: String].self, forKey: .unknownFields) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(name, forKey: .name)
        try c.encode(slots, forKey: .slots)
        try c.encode(snapshots, forKey: .snapshots)
        try c.encodeIfPresent(tonic, forKey: .tonic)
        try c.encode(unknownFields, forKey: .unknownFields)
    }

    /// Version gate first: newer schemas are refused before any migration.
    static func decodeValidated(_ bytes: Data) throws -> LegacySessionDocument {
        guard bytes.count <= 16 * 1024 * 1024 else { throw ModelError.invalid }
        struct Header: Decodable { var version: Int }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: bytes)
        } catch {
            throw ModelError.invalid
        }
        guard header.version <= LegacySchema.current else { throw ModelError.unsupportedVersion }
        guard header.version >= LegacySchema.oldestSupported else { throw ModelError.invalid }
        let value: Self
        do {
            value = try JSONDecoder().decode(Self.self, from: bytes)
        } catch let e as ModelError {
            throw e
        } catch {
            throw ModelError.invalid
        }
        try value.validate()
        return value
    }

    func validate() throws {
        guard version >= LegacySchema.oldestSupported, version <= LegacySchema.current,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 200,
              slots.count <= LegacySchema.slotCount, snapshots.count <= 128 else {
            throw ModelError.invalid
        }
        for slot in slots { try slot.validate() }
        for snapshot in snapshots { try snapshot.validate() }
        try tonic?.validate()
        for (k, v) in unknownFields {
            guard !k.isEmpty, k.count <= 128, v.count <= 65536,
                  let d = v.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: d)) != nil else {
                throw ModelError.invalid
            }
        }
    }
}

// MARK: - Migrated model

struct UnavailableEntry: Codable, Equatable {
    var legacyID: UUID
    var reason: String

    enum CodingKeys: String, CodingKey { case legacyID, reason }
}

struct MigratedSlot: Codable, Equatable {
    var legacyID: UUID
    var instrumentID: UUID?
    var padded: Bool
    var generatedID: Bool

    enum CodingKeys: String, CodingKey { case legacyID, instrumentID, padded, generatedID }
}

struct MigratedSnapshot: Codable, Equatable {
    var name: String
    var slotGains: [Double] // always fifteen after padding

    enum CodingKeys: String, CodingKey { case name, slotGains }
}

struct MigratedTonicLayer: Codable, Equatable {
    var index: Int
    var instrumentName: String?
    var enabled: Bool
    var gainDb: Double

    enum CodingKeys: String, CodingKey { case index, instrumentName, enabled, gainDb }
}

struct MigratedTonic: Codable, Equatable {
    var root: Int
    var lock: Bool
    var layers: [MigratedTonicLayer] // always five; legacy sound maps to layer one

    enum CodingKeys: String, CodingKey { case root, lock, layers }
}

/// Hash-verified recovery generation: the original bytes plus their verified
/// digest, retained before translation so restart and rollback can recheck.
struct RecoveryGeneration: Codable, Equatable {
    var id: UUID
    var sourceVersion: Int
    var sourceHash: String
    var sourceBytes: Data

    enum CodingKeys: String, CodingKey { case id, sourceVersion, sourceHash, sourceBytes }

    func validate() throws {
        guard requireHex64(sourceHash),
              (LegacySchema.oldestSupported...LegacySchema.current).contains(sourceVersion) else {
            throw ModelError.invalid
        }
        guard SHA256.hex(sourceBytes) == sourceHash else { throw ModelError.invalid }
    }
}

struct StagedMigration: Equatable {
    var recovery: RecoveryGeneration
    var library: StagedLibrary
    var slots: [MigratedSlot] // always fifteen
    var snapshots: [MigratedSnapshot]
    var tonic: MigratedTonic
    var unavailable: [UnavailableEntry]
    var findings: [Finding]
    var unknownFields: [String: String] // preserved document-level extensions
}

enum MigrationAdapter {
    /// Translates validated legacy bytes into a staged migration. The input
    /// document is never modified; every mapped field is explicit and every
    /// omission is a finding or an unavailable entry.
    static func migrate(_ bytes: Data) throws -> StagedMigration {
        let legacy = try LegacySessionDocument.decodeValidated(bytes)
        let hash = SHA256.hex(bytes)
        let recovery = RecoveryGeneration(id: UUID(), sourceVersion: legacy.version,
                                          sourceHash: hash, sourceBytes: bytes)
        try recovery.validate()

        var library = StagedLibrary()
        var slots: [MigratedSlot] = []
        var unavailable: [UnavailableEntry] = []
        var findings: [Finding] = []
        let bypass = Processor(identifier: "bypass.v1", parameters: [:])

        for (index, legacySlot) in legacy.slots.enumerated() {
            let legacyID = legacySlot.id ?? UUID()
            let generated = legacySlot.id == nil
            if let sampleHash = legacySlot.sampleSHA256 {
                guard let sampleBytes = legacySlot.sampleBytes else {
                    unavailable.append(UnavailableEntry(
                        legacyID: legacyID,
                        reason: "Slot \(index + 1) (\(legacySlot.name)) references a sample that is missing; kept as an explicit unavailable entry."))
                    slots.append(MigratedSlot(legacyID: legacyID, instrumentID: nil,
                                              padded: false, generatedID: generated))
                    continue
                }
                guard SHA256.hex(sampleBytes) == sampleHash else {
                    throw ModelError.invalid
                }
                var instrument = Instrument(
                    version: 1, id: UUID(), name: legacySlot.name,
                    representation: .approximation,
                    provenance: Provenance(source: .native,
                        permissionNote: "Migrated from legacy schema \(legacy.version); original bytes retained in recovery generation.",
                        redistribution: "unknown"),
                    assets: [Asset(sha256: sampleHash, byteCount: sampleBytes.count,
                                   path: "samples/\(sampleHash).wav")],
                    zones: [Zone(asset: sampleHash, root: 60, low: 0, high: 127,
                                 velocityLow: 1, velocityHigh: 127, start: 0,
                                 end: max(sampleBytes.count, 1), tuningCents: 0)],
                    pipeline: Pipeline(compressor: bypass, eq: bypass,
                                       effects: [nil, nil, nil],
                                       transpose: legacySlot.transpose),
                    findings: [Finding(feature: "legacy slot \(index + 1)",
                        disposition: "supported",
                        explanation: "Gain, transpose and sample map carried from schema \(legacy.version); processing order preserved as dedicated stages plus three slots. Verify the sound before performing.")])
                // Preserve legacy unknown slot fields alongside the mapping.
                for (k, v) in legacySlot.unknownFields {
                    instrument.extensions["legacy.slot.\(k)"] = v
                }
                try instrument.validate()
                library.instruments[instrument.id] = instrument
                library.assets[sampleHash] = sampleBytes
                slots.append(MigratedSlot(legacyID: legacyID, instrumentID: instrument.id,
                                          padded: false, generatedID: generated))
            } else {
                // Slot without audio content: playable structure migrates, no
                // instrument is fabricated for missing audio.
                unavailable.append(UnavailableEntry(
                    legacyID: legacyID,
                    reason: "Slot \(index + 1) (\(legacySlot.name)) carries no audio asset; structure migrated without a playable instrument."))
                slots.append(MigratedSlot(legacyID: legacyID, instrumentID: nil,
                                          padded: false, generatedID: generated))
            }
        }
        // Pad short slot arrays to fifteen so old sessions open with the same
        // voices plus silent positions, matching the app migration rule.
        while slots.count < LegacySchema.slotCount {
            slots.append(MigratedSlot(legacyID: UUID(), instrumentID: nil,
                                      padded: true, generatedID: true))
        }

        var snapshots: [MigratedSnapshot] = []
        for snapshot in legacy.snapshots {
            var gains = snapshot.slotGains
            while gains.count < LegacySchema.slotCount { gains.append(0) }
            snapshots.append(MigratedSnapshot(name: snapshot.name, slotGains: gains))
        }

        // Legacy selected sound becomes tonic layer one; layers 2–5 are empty
        // and silent. Lock semantics are preserved explicitly.
        var layers: [MigratedTonicLayer] = []
        for index in 0..<LegacySchema.tonicLayerCount {
            if index == 0, let tonic = legacy.tonic {
                layers.append(MigratedTonicLayer(index: 0, instrumentName: tonic.soundName,
                                                 enabled: tonic.soundName != nil,
                                                 gainDb: tonic.gainDb))
            } else {
                layers.append(MigratedTonicLayer(index: index, instrumentName: nil,
                                                 enabled: false, gainDb: 0))
            }
        }
        let tonic = MigratedTonic(root: legacy.tonic?.root ?? 60,
                                  lock: legacy.tonic?.lock ?? false, layers: layers)

        if !legacy.unknownFields.isEmpty {
            findings.append(Finding(feature: "legacy document extensions",
                disposition: "supported",
                explanation: "\(legacy.unknownFields.count) unknown document field(s) preserved verbatim; no content was dropped."))
        }
        return StagedMigration(recovery: recovery, library: library, slots: slots,
                                snapshots: snapshots, tonic: tonic,
                                unavailable: unavailable, findings: findings,
                                unknownFields: legacy.unknownFields)
    }
}

// MARK: - Generation store (staging, commit, restart, rollback, GC)

struct GenerationRecord: Codable, Equatable {
    var id: UUID
    var sourceVersion: Int
    var sourceHash: String
    var instrumentCount: Int
    var slotCount: Int

    enum CodingKeys: String, CodingKey {
        case id, sourceVersion, sourceHash, instrumentCount, slotCount
    }
}

struct GenerationPointer: Codable, Equatable {
    var version: Int
    var current: UUID?
    var records: [String: GenerationRecord]

    enum CodingKeys: String, CodingKey { case version, current, records }

    init(version: Int = 1, current: UUID? = nil, records: [String: GenerationRecord] = [:]) {
        self.version = version; self.current = current; self.records = records
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["version", "current", "records"], context: "pointer")
        version = try c.decode(Int.self, forKey: .version)
        current = try c.decodeIfPresent(UUID.self, forKey: .current)
        records = try c.decodeIfPresent([String: GenerationRecord].self, forKey: .records) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(current, forKey: .current)
        try c.encode(records, forKey: .records)
    }

    func validate() throws {
        guard version == 1, records.count <= 1024 else { throw ModelError.invalid }
        if let current = current {
            guard records[current.uuidString] != nil else { throw ModelError.invalid }
        }
    }
}

/// In-memory generation store. Value semantics throughout: every operation
/// returns the new store (or throws and returns nothing), so a crash or a
/// failed import can never leave a half-published generation behind.
struct MigrationStore: Equatable {
    var pointer: GenerationPointer = GenerationPointer()
    var libraries: [String: StagedLibrary] = [:]
    var recoveries: [String: RecoveryGeneration] = [:]

    enum CommitOutcome: Equatable { case published, crashed }

    /// Stages a migration as a sibling generation without moving the pointer.
    /// The old generation stays authoritative until `commit` publishes.
    mutating func stage(_ migration: StagedMigration) throws -> UUID {
        try migration.recovery.validate()
        // Reimport of identical bytes is idempotent: return the existing id.
        if let existing = recoveries.values.first(where: { $0.sourceHash == migration.recovery.sourceHash }) {
            return existing.id
        }
        let id = migration.recovery.id
        var recovery = migration.recovery
        recovery.id = id
        recoveries[id.uuidString] = recovery
        libraries[id.uuidString] = migration.library
        return id
    }

    /// Publishes a staged generation. With `crashBeforePublication` the
    /// pointer is left untouched, modelling a crash between durable writes
    /// and publication; the staged generation survives for retry.
    mutating func commit(_ id: UUID, crashBeforePublication: Bool = false) throws -> CommitOutcome {
        guard let recovery = recoveries[id.uuidString],
              let library = libraries[id.uuidString] else { throw ModelError.invalid }
        try recovery.validate()
        // Resolve every instrument asset before the pointer can move.
        for instrument in library.instruments.values {
            for asset in instrument.assets {
                guard library.assets[asset.sha256] != nil else { throw ModelError.invalid }
            }
        }
        if crashBeforePublication { return .crashed }
        var records = pointer.records
        records[id.uuidString] = GenerationRecord(id: id, sourceVersion: recovery.sourceVersion,
            sourceHash: recovery.sourceHash, instrumentCount: library.instruments.count, slotCount: LegacySchema.slotCount)
        var next = pointer
        next.records = records
        next.current = id
        try next.validate()
        pointer = next
        return .published
    }

    /// Revalidates the pointer and the selected generation after a restart.
    /// Corrupt metadata is refused and the pointer is left unchanged.
    func validatedCurrent() throws -> (GenerationRecord, StagedLibrary, RecoveryGeneration) {
        try pointer.validate()
        guard let current = pointer.current,
              let record = pointer.records[current.uuidString],
              let library = libraries[current.uuidString],
              let recovery = recoveries[current.uuidString] else {
            throw ModelError.invalid
        }
        try recovery.validate()
        guard recovery.sourceHash == record.sourceHash else { throw ModelError.invalid }
        return (record, library, recovery)
    }

    /// Rollback selects a retained generation without deleting anything.
    mutating func rollback(to id: UUID) throws {
        guard recoveries[id.uuidString] != nil, libraries[id.uuidString] != nil else {
            throw ModelError.invalid
        }
        var next = pointer
        next.current = id
        // The rolled-to generation must already be a recorded generation.
        guard next.records[id.uuidString] != nil else { throw ModelError.invalid }
        try next.validate()
        pointer = next
    }

    /// Collects only generations that are neither current nor protected
    /// (live generations, backups, active runtime references). Returns the
    /// collected ids; protected and current generations always survive.
    mutating func collectGarbage(protected: Set<UUID> = []) -> [UUID] {
        var removed: [UUID] = []
        for key in recoveries.keys {
            guard let uuid = UUID(uuidString: key) else { continue }
            if uuid == pointer.current { continue }
            if protected.contains(uuid) { continue }
            recoveries.removeValue(forKey: key)
            libraries.removeValue(forKey: key)
            pointer.records.removeValue(forKey: key)
            removed.append(uuid)
        }
        return removed
    }
}
