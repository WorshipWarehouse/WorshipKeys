import Foundation

// Universal Worship Keys five-layer tonic pool — F08 review prototype.
// Foundation-only contract for a dedicated tonic instrument subsystem that is
// independent of normal patch layers. Five stable layers each carry their own
// instrument reference, gain, harmonic role, pan, processing and enabled
// state; a shared root/harmonic policy, fade and lock state govern key
// changes. Changing key prepares replacement voices before fading old ones;
// sustain/note ownership uses explicit voice records with bounded retirement
// so tails can never grow without bound. Panic releases both pools without
// saving a changed session. This performs no audio rendering and claims no
// sonic character; physical-device memory/CPU evidence determines actual
// supported limits. See Docs/UNIVERSAL-KEYS-FOUNDATION.md.

enum TonicTonality: String, Codable, Equatable {
    case major
    case minor
}

/// Harmonic role per layer; the engine voices each layer at its own pitch
// relative to the shared root rather than retriggering one note everywhere.
enum TonicRole: String, Codable, Equatable {
    case root
    case fifth
    case chordTexture
    case upperOctave
    case shimmer
}

struct TonicLayer: Codable, Equatable {
    var id: UUID
    var index: Int
    var instrumentID: UUID?
    var gainDb: Double
    var pan: Double
    var role: TonicRole
    var enabled: Bool

    enum CodingKeys: String, CodingKey {
        case id, index, instrumentID, gainDb, pan, role, enabled
    }

    init(id: UUID = UUID(), index: Int, instrumentID: UUID? = nil,
         gainDb: Double = 0, pan: Double = 0, role: TonicRole = .root,
         enabled: Bool = false) {
        self.id = id; self.index = index; self.instrumentID = instrumentID
        self.gainDb = gainDb; self.pan = pan; self.role = role; self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["id", "index", "instrumentID", "gainDb", "pan", "role", "enabled"],
                       context: "tonicLayer")
        id = try c.decode(UUID.self, forKey: .id)
        index = try c.decode(Int.self, forKey: .index)
        instrumentID = try c.decodeIfPresent(UUID.self, forKey: .instrumentID)
        gainDb = try c.decode(Double.self, forKey: .gainDb)
        pan = try c.decode(Double.self, forKey: .pan)
        role = try c.decode(TonicRole.self, forKey: .role)
        enabled = try c.decode(Bool.self, forKey: .enabled)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(index, forKey: .index)
        try c.encodeIfPresent(instrumentID, forKey: .instrumentID)
        try c.encode(gainDb, forKey: .gainDb)
        try c.encode(pan, forKey: .pan)
        try c.encode(role, forKey: .role)
        try c.encode(enabled, forKey: .enabled)
    }

    func validate() throws {
        guard (0..<5).contains(index), gainDb.isFinite, (-60...12).contains(gainDb),
              pan.isFinite, (-1...1).contains(pan) else { throw ModelError.invalid }
        if enabled {
            guard instrumentID != nil else { throw ModelError.invalid }
        }
    }
}

/// One owned tonic voice. Value-type ownership record: the engine renders
/// these, the model tracks who owns what across key changes and Panic.
struct TonicVoice: Codable, Equatable {
    var id: UUID
    var layerIndex: Int
    var root: Int
    var generation: Int

    enum CodingKeys: String, CodingKey { case id, layerIndex, root, generation }
}

struct RetiringVoice: Codable, Equatable {
    var voice: TonicVoice
    /// Milliseconds of fade/tail budget left before the voice must drop.
    var remainingMs: Int

    enum CodingKeys: String, CodingKey { case voice, remainingMs }
}

struct TonicPool: Codable, Equatable {
    static let layerCount = 5
    /// Bounded tail retirement: at most two old generations fade at once.
    static let maxRetiringGenerations = 2
    /// Admission budget: five tonic voices plus retiring tails share the
    /// device budget with the fifteen patch positions and retiring plugins.
    static let maxActiveVoices = 5
    static let maxRetiringVoices = 15
    static let maxInstruments = 20

    var version: Int
    var layers: [TonicLayer]
    var root: Int
    var tonality: TonicTonality
    var fadeMs: Int
    var lock: Bool
    var masterGainDb: Double
    var generation: Int
    var activeVoices: [TonicVoice]
    var retiring: [RetiringVoice]

    enum CodingKeys: String, CodingKey {
        case version, layers, root, tonality, fadeMs, lock,
             masterGainDb, generation, activeVoices, retiring
    }

    init(version: Int = 1, layers: [TonicLayer], root: Int = 60,
         tonality: TonicTonality = .major, fadeMs: Int = 800,
         lock: Bool = false, masterGainDb: Double = 0,
         generation: Int = 0, activeVoices: [TonicVoice] = [],
         retiring: [RetiringVoice] = []) {
        self.version = version; self.layers = layers; self.root = root
        self.tonality = tonality; self.fadeMs = fadeMs; self.lock = lock
        self.masterGainDb = masterGainDb; self.generation = generation
        self.activeVoices = activeVoices; self.retiring = retiring
    }

    /// Five empty, silent layers with stable per-index identities.
    static func empty(root: Int = 60) -> TonicPool {
        let roles: [TonicRole] = [.root, .fifth, .chordTexture, .upperOctave, .shimmer]
        let layers = (0..<layerCount).map {
            TonicLayer(index: $0, role: roles[$0])
        }
        return TonicPool(layers: layers, root: root)
    }

    /// Adopts a legacy single-sound tonic into layer one; layers 2–5 stay
    /// empty and silent. Preserves the legacy enable and lock semantics.
    static func fromLegacy(instrumentID: UUID?, instrumentName _: String?,
                           root: Int, gainDb: Double, lock: Bool) -> TonicPool {
        var pool = TonicPool.empty(root: root)
        pool.lock = lock
        pool.layers[0].instrumentID = instrumentID
        pool.layers[0].gainDb = gainDb
        pool.layers[0].role = .root
        pool.layers[0].enabled = instrumentID != nil
        return pool
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["version", "layers", "root", "tonality", "fadeMs", "lock",
                                 "masterGainDb", "generation", "activeVoices", "retiring"],
                       context: "tonicPool")
        version = try c.decode(Int.self, forKey: .version)
        layers = try c.decode([TonicLayer].self, forKey: .layers)
        root = try c.decode(Int.self, forKey: .root)
        tonality = try c.decode(TonicTonality.self, forKey: .tonality)
        fadeMs = try c.decode(Int.self, forKey: .fadeMs)
        lock = try c.decode(Bool.self, forKey: .lock)
        masterGainDb = try c.decode(Double.self, forKey: .masterGainDb)
        generation = try c.decode(Int.self, forKey: .generation)
        activeVoices = try c.decodeIfPresent([TonicVoice].self, forKey: .activeVoices) ?? []
        retiring = try c.decodeIfPresent([RetiringVoice].self, forKey: .retiring) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(layers, forKey: .layers)
        try c.encode(root, forKey: .root)
        try c.encode(tonality, forKey: .tonality)
        try c.encode(fadeMs, forKey: .fadeMs)
        try c.encode(lock, forKey: .lock)
        try c.encode(masterGainDb, forKey: .masterGainDb)
        try c.encode(generation, forKey: .generation)
        try c.encode(activeVoices, forKey: .activeVoices)
        try c.encode(retiring, forKey: .retiring)
    }

    static func decodeValidated(_ bytes: Data) throws -> TonicPool {
        guard bytes.count <= 16 * 1024 * 1024 else { throw ModelError.invalid }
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
        guard version == 1, layers.count == Self.layerCount,
              layers.map(\.index) == [0, 1, 2, 3, 4],
              Set(layers.map(\.id)).count == Self.layerCount,
              (0...127).contains(root), fadeMs >= 0, fadeMs <= 10000,
              masterGainDb.isFinite, (-60...12).contains(masterGainDb),
              generation >= 0,
              activeVoices.count <= Self.maxActiveVoices,
              retiring.count <= Self.maxRetiringVoices,
              activeVoices.allSatisfy({ (0..<Self.layerCount).contains($0.layerIndex) }) else {
            throw ModelError.invalid
        }
        for layer in layers { try layer.validate() }
    }
}

// MARK: - Key changes, snapshots, recall, Panic

struct TonicSnapshot: Codable, Equatable {
    var root: Int
    var tonality: TonicTonality
    var layers: [TonicSnapshotLayer]
    var masterGainDb: Double

    struct TonicSnapshotLayer: Codable, Equatable {
        var enabled: Bool
        var gainDb: Double

        enum CodingKeys: String, CodingKey { case enabled, gainDb }
    }

    enum CodingKeys: String, CodingKey { case root, tonality, layers, masterGainDb }
}

enum TonicRecall: Equatable {
    case keptLive
    case adopted
}

enum TonicPoolOps {
    /// Prepares replacement voices at the new root before fading old ones:
    /// the returned pool already voices the new key while `retired` carries
    /// the previous voices with their fade budget. Bounded: exceeding the
    /// retiring cap throws instead of growing tails without limit.
    static func beginKeyChange(_ pool: TonicPool, newRoot: Int) throws ->
        (pool: TonicPool, retired: [TonicVoice]) {
        guard (0...127).contains(newRoot) else { throw ModelError.invalid }
        var next = pool
        let previous = pool.activeVoices
        let moved = previous.map { RetiringVoice(voice: $0, remainingMs: pool.fadeMs) }
        guard next.retiring.count + moved.count <= TonicPool.maxRetiringVoices else {
            throw ModelError.quotaExceeded("retiring voices would exceed \(TonicPool.maxRetiringVoices)")
        }
        // The resulting tail set may hold at most maxRetiringGenerations old
        // generations: a fourth overlapping key change throws instead of
        // letting tails accumulate across unbounded generations.
        let resultingGenerations = Set(next.retiring.map { $0.voice.generation })
            .union(previous.map(\.generation))
        guard resultingGenerations.count <= TonicPool.maxRetiringGenerations else {
            throw ModelError.quotaExceeded("retiring generations would exceed \(TonicPool.maxRetiringGenerations)")
        }
        next.generation += 1
        next.root = newRoot
        next.retiring += moved
        next.activeVoices = next.layers
            .filter { $0.enabled && $0.instrumentID != nil }
            .map { TonicVoice(id: UUID(), layerIndex: $0.index, root: newRoot, generation: next.generation) }
        guard next.activeVoices.count <= TonicPool.maxActiveVoices else {
            throw ModelError.invalid
        }
        try next.validate()
        return (next, previous)
    }

    /// Advances tail retirement by `elapsedMs`. Returns the dropped voices;
    /// the pool keeps the rest. Deterministic: no timers, no threads.
    static func tickRetirement(_ pool: TonicPool, elapsedMs: Int) throws ->
        (pool: TonicPool, dropped: [TonicVoice]) {
        guard elapsedMs >= 0, elapsedMs <= 3_600_000 else { throw ModelError.invalid }
        var next = pool
        var dropped: [TonicVoice] = []
        var kept: [RetiringVoice] = []
        for var entry in next.retiring {
            entry.remainingMs -= elapsedMs
            if entry.remainingMs <= 0 {
                dropped.append(entry.voice)
            } else {
                kept.append(entry)
            }
        }
        next.retiring = kept
        try next.validate()
        return (next, dropped)
    }

    static func captureSnapshot(_ pool: TonicPool) -> TonicSnapshot {
        TonicSnapshot(root: pool.root, tonality: pool.tonality,
            layers: pool.layers.map { TonicSnapshot.TonicSnapshotLayer(enabled: $0.enabled, gainDb: $0.gainDb) },
            masterGainDb: pool.masterGainDb)
    }

    /// Applies a snapshot to the pool. A locked snapshot leaves the live
    /// pool untouched; an unlocked one adopts root, tonality, per-layer
    /// enable/gain and master gain, then revoices the active key.
    static func applySnapshot(_ pool: TonicPool, _ snapshot: TonicSnapshot,
                              snapshotLocked: Bool) throws -> (TonicPool, TonicRecall) {
        guard snapshot.layers.count == TonicPool.layerCount else { throw ModelError.invalid }
        if snapshotLocked { return (pool, .keptLive) }
        var next = pool
        next.root = snapshot.root
        next.tonality = snapshot.tonality
        next.masterGainDb = snapshot.masterGainDb
        for (index, saved) in snapshot.layers.enumerated() {
            // Enablement without an instrument is refused: never voice silence.
            if saved.enabled, next.layers[index].instrumentID == nil {
                throw ModelError.invalid
            }
            next.layers[index].enabled = saved.enabled
            next.layers[index].gainDb = saved.gainDb
        }
        next.generation += 1
        next.activeVoices = next.layers
            .filter { $0.enabled && $0.instrumentID != nil }
            .map { TonicVoice(id: UUID(), layerIndex: $0.index, root: next.root, generation: next.generation) }
        try next.validate()
        return (next, .adopted)
    }

    /// Patch recall. A patch-locked pool keeps the live tonic; an unlocked
    /// patch with no saved state continues the live pool unchanged; an
    /// unlocked patch with saved state adopts it.
    static func applyPatchRecall(_ pool: TonicPool, saved: TonicPool?,
                                 patchLocked: Bool) throws -> (TonicPool, TonicRecall) {
        if patchLocked { return (pool, .keptLive) }
        guard let saved = saved else { return (pool, .keptLive) }
        try saved.validate()
        return (saved, .adopted)
    }

    /// Panic releases every active and retiring voice without saving a
    /// changed session: the returned pool is silent and the released IDs let
    /// the engine stop exactly what was owned. Saved state is untouched by
    /// construction — it is not a parameter here.
    static func panic(_ pool: TonicPool) -> (pool: TonicPool, released: [TonicVoice]) {
        var next = pool
        let released = next.activeVoices + next.retiring.map(\.voice)
        next.activeVoices = []
        next.retiring = []
        return (next, released)
    }

    /// Admission budget: every enabled layer must resolve an instrument in
    /// the library, and the pool plus retiring tails must fit the declared
    /// device budget shared with the fifteen patch positions.
    static func validateAgainstLibrary(_ pool: TonicPool, library: StagedLibrary,
                                       rackVoices: Int = 15) throws {
        try pool.validate()
        for layer in pool.layers where layer.enabled {
            guard let id = layer.instrumentID,
                  library.instruments[id] != nil else { throw ModelError.invalid }
        }
        let total = pool.activeVoices.count + pool.retiring.count + rackVoices
        guard total <= TonicPool.maxInstruments + TonicPool.maxRetiringVoices else {
            throw ModelError.quotaExceeded("tonic admission would exceed the device budget")
        }
    }
}
