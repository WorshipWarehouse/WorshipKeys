import Foundation

// Universal Worship Keys canonical instrument model — review prototype.
// Foundation-only. No runtime, filesystem, archive extraction or playback
// dependencies. Admission always goes through `Instrument.decodeValidated`;
// bare `Codable` synthesis is not an admission API (see strict unknown-field
// checks below). This file implements the F03/UKEY-002 model contract:
// complete zone/controller/processor/plugin schemas, content fingerprint,
// source-hash verification, processor-specific ranges and playable-capability
// resolution. It does not implement transport security (F04/F06), migration
// (F05) or audio rendering. All limits are provisional and need device
// qualification; see Docs/UNIVERSAL-KEYS-FOUNDATION.md.

public enum ModelError: Error, Equatable {
    case unsupportedVersion
    case invalid
    case unknownField(String)
}

public enum SourceKind: String, Codable {
    case native, mainStage, ableton, nord, audioUnit, sample
}

/// Portable instrument family. Distinct from `SourceKind` (where the sound
/// came from): this declares what the converted instrument needs to play.
public enum InstrumentType: String, Codable {
    case multisampler, synthesizer, plugin, externalMIDI
}

public enum Representation: String, Codable {
    case nativeVerified, approximation, captured, pluginRequired, externalMIDI, unsupported
}

/// Playable-capability resolution. A parsed file or finite render never
/// upgrades fidelity by itself; callers must resolve this against the
/// actual device (installed plugins, sample assets, evidence checks).
public enum Playability: String, Codable, Equatable {
    case playableNative
    case requiresPlugin
    case requiresCapture
    case requiresAssets, requiresCapabilities, requiresExternalMIDI
    case playablePlugin, playableExternalMIDI
    case unplayable
}

// MARK: - SHA-256 (self-contained, no CryptoKit dependency)

/// Minimal SHA-256 over bytes, returning lowercase hex. Included so the
/// Foundation-only model can verify exact source/asset bytes and compute a
/// canonical-content fingerprint on every platform (macOS/iPadOS/Linux CI).
private struct SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]
    @inline(__always) private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
    static func hex(_ bytes: [UInt8]) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var msg = bytes
        let bitLen = UInt64(bytes.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in (0..<8).reversed() { msg.append(UInt8((bitLen >> (i * 8)) & 0xff)) }
        var w = [UInt32](repeating: 0, count: 64)
        var i = 0
        while i < msg.count {
            for t in 0..<16 {
                w[t] = (UInt32(msg[i + t * 4]) << 24) | (UInt32(msg[i + t * 4 + 1]) << 16) | (UInt32(msg[i + t * 4 + 2]) << 8) | UInt32(msg[i + t * 4 + 3])
            }
            for t in 16..<64 {
                let s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >> 3)
                let s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >> 10)
                w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for t in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[t] &+ w[t]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
            i += 64
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
    static func hex(_ data: Data) -> String { hex([UInt8](data)) }
    static func hex(_ string: String) -> String { hex([UInt8](string.utf8)) }
}

// MARK: - Shared validation helpers

func requireHex64(_ s: String) -> Bool {
    s.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

private struct AnyJSONKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private func strictKeys(_ decoder: Decoder, allowed: Set<String>, context: String) throws {
    // Enum CodingKeys.allKeys omits unknown keys before validation can see them.
    let keys = try decoder.container(keyedBy: AnyJSONKey.self).allKeys.map(\.stringValue)
    for key in keys.sorted() where !allowed.contains(key) {
        throw ModelError.unknownField("\(context).\(key)")
    }
}

// MARK: - Assets

public struct Asset: Codable, Equatable {
    public var sha256: String
    public var byteCount: Int
    public var path: String

    enum CodingKeys: String, CodingKey { case sha256, byteCount, path }

    public init(sha256: String, byteCount: Int, path: String) {
        self.sha256 = sha256; self.byteCount = byteCount; self.path = path
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder, allowed: ["sha256", "byteCount", "path"], context: "asset")
        sha256 = try c.decode(String.self, forKey: .sha256)
        byteCount = try c.decode(Int.self, forKey: .byteCount)
        path = try c.decode(String.self, forKey: .path)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sha256, forKey: .sha256)
        try c.encode(byteCount, forKey: .byteCount)
        try c.encode(path, forKey: .path)
    }

    public func validate() throws {
        guard requireHex64(sha256), byteCount > 0,
              path == "samples/\(sha256).wav" else { throw ModelError.invalid }
    }
}

// MARK: - Zones

/// One multisample zone. Frame indices use [start, end); nil loop means no
/// loop. Crossfade, curve, tuning and group fields are part of the
/// authoritative map — converters must not silently drop them.
public struct Zone: Codable, Equatable {
    public var asset: String
    public var root: Int
    public var low: Int
    public var high: Int
    public var velocityLow: Int
    public var velocityHigh: Int
    public var start: Int
    public var end: Int
    public var loopStart: Int?
    public var loopEnd: Int?
    public var tuningCents: Double
    // Added in the F03 contract; defaulted so existing fixtures still decode.
    public var keyCrossfade: Int = 0
    public var velocityCrossfade: Int = 0
    public var velocityCurve: String = "linear"
    public var voiceGroup: Int? = nil
    public var releaseGroup: Int? = nil

    enum CodingKeys: String, CodingKey {
        case asset, root, low, high, velocityLow, velocityHigh, start, end,
             loopStart, loopEnd, tuningCents, velocityCrossfade, velocityCurve,
             voiceGroup, releaseGroup, keyCrossfade
    }

    public init(asset: String, root: Int, low: Int, high: Int,
         velocityLow: Int, velocityHigh: Int, start: Int, end: Int,
         loopStart: Int? = nil, loopEnd: Int? = nil, tuningCents: Double = 0,
         keyCrossfade: Int = 0, velocityCrossfade: Int = 0, velocityCurve: String = "linear",
         voiceGroup: Int? = nil, releaseGroup: Int? = nil) {
        self.asset = asset; self.root = root; self.low = low; self.high = high
        self.velocityLow = velocityLow; self.velocityHigh = velocityHigh
        self.start = start; self.end = end
        self.loopStart = loopStart; self.loopEnd = loopEnd
        self.tuningCents = tuningCents
        self.keyCrossfade = keyCrossfade
        self.velocityCrossfade = velocityCrossfade; self.velocityCurve = velocityCurve
        self.voiceGroup = voiceGroup; self.releaseGroup = releaseGroup
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["asset", "root", "low", "high", "velocityLow", "velocityHigh",
                                 "start", "end", "loopStart", "loopEnd", "tuningCents",
                                 "velocityCrossfade", "velocityCurve", "voiceGroup", "releaseGroup", "keyCrossfade"],
                       context: "zone")
        asset = try c.decode(String.self, forKey: .asset)
        root = try c.decode(Int.self, forKey: .root)
        low = try c.decode(Int.self, forKey: .low)
        high = try c.decode(Int.self, forKey: .high)
        velocityLow = try c.decode(Int.self, forKey: .velocityLow)
        velocityHigh = try c.decode(Int.self, forKey: .velocityHigh)
        start = try c.decode(Int.self, forKey: .start)
        end = try c.decode(Int.self, forKey: .end)
        loopStart = try c.decodeIfPresent(Int.self, forKey: .loopStart)
        loopEnd = try c.decodeIfPresent(Int.self, forKey: .loopEnd)
        tuningCents = try c.decode(Double.self, forKey: .tuningCents)
        keyCrossfade = try c.decodeIfPresent(Int.self, forKey: .keyCrossfade) ?? 0
        velocityCrossfade = try c.decodeIfPresent(Int.self, forKey: .velocityCrossfade) ?? 0
        velocityCurve = try c.decodeIfPresent(String.self, forKey: .velocityCurve) ?? "linear"
        voiceGroup = try c.decodeIfPresent(Int.self, forKey: .voiceGroup)
        releaseGroup = try c.decodeIfPresent(Int.self, forKey: .releaseGroup)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(asset, forKey: .asset)
        try c.encode(root, forKey: .root)
        try c.encode(low, forKey: .low)
        try c.encode(high, forKey: .high)
        try c.encode(velocityLow, forKey: .velocityLow)
        try c.encode(velocityHigh, forKey: .velocityHigh)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encodeIfPresent(loopStart, forKey: .loopStart)
        try c.encodeIfPresent(loopEnd, forKey: .loopEnd)
        try c.encode(tuningCents, forKey: .tuningCents)
        try c.encode(keyCrossfade, forKey: .keyCrossfade)
        try c.encode(velocityCrossfade, forKey: .velocityCrossfade)
        try c.encode(velocityCurve, forKey: .velocityCurve)
        try c.encodeIfPresent(voiceGroup, forKey: .voiceGroup)
        try c.encodeIfPresent(releaseGroup, forKey: .releaseGroup)
    }

    public func validate() throws {
        guard (0...127).contains(root), (0...127).contains(low), (low...127).contains(high),
              (1...127).contains(velocityLow), (velocityLow...127).contains(velocityHigh),
              start >= 0, end > start, tuningCents.isFinite,
              (-2400...2400).contains(tuningCents) else { throw ModelError.invalid }
        guard ["linear", "convex", "concave", "exponential", "sCurve"].contains(velocityCurve) else {
            throw ModelError.invalid
        }
        guard (0...(high - low)).contains(keyCrossfade) else { throw ModelError.invalid }
        let span = velocityHigh - velocityLow
        guard (0...127).contains(velocityCrossfade), velocityCrossfade <= span else {
            throw ModelError.invalid
        }
        if let g = voiceGroup { guard (0...255).contains(g) else { throw ModelError.invalid } }
        if let g = releaseGroup { guard (0...255).contains(g) else { throw ModelError.invalid } }
        switch (loopStart, loopEnd) {
        case (nil, nil): break
        case let (a?, b?) where a >= start && b > a && b <= end: break
        default: throw ModelError.invalid
        }
    }
}

// MARK: - Controllers

/// Per-instrument controller routing. Ranges are stored (not just on/off) so
/// a converter can report inversion and limits instead of dropping them.
public struct ControllerMap: Codable, Equatable {
    public var sustainEnabled: Bool = true
    public var cc1Min: Double = 0
    public var cc1Max: Double = 1
    public var aftertouchEnabled: Bool = false
    public var expressionMin: Double = 0
    public var expressionMax: Double = 1
    public var pitchBendSemitones: Int = 2
    public var pitchBendInverted: Bool = false

    enum CodingKeys: String, CodingKey {
        case sustainEnabled, cc1Min, cc1Max, aftertouchEnabled,
             expressionMin, expressionMax, pitchBendSemitones, pitchBendInverted
    }

    public init(sustainEnabled: Bool = true, cc1Min: Double = 0, cc1Max: Double = 1,
         aftertouchEnabled: Bool = false, expressionMin: Double = 0, expressionMax: Double = 1,
         pitchBendSemitones: Int = 2, pitchBendInverted: Bool = false) {
        self.sustainEnabled = sustainEnabled
        self.cc1Min = cc1Min; self.cc1Max = cc1Max
        self.aftertouchEnabled = aftertouchEnabled
        self.expressionMin = expressionMin; self.expressionMax = expressionMax
        self.pitchBendSemitones = pitchBendSemitones
        self.pitchBendInverted = pitchBendInverted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["sustainEnabled", "cc1Min", "cc1Max", "aftertouchEnabled",
                                 "expressionMin", "expressionMax", "pitchBendSemitones", "pitchBendInverted"],
                       context: "controllers")
        sustainEnabled = try c.decodeIfPresent(Bool.self, forKey: .sustainEnabled) ?? true
        cc1Min = try c.decodeIfPresent(Double.self, forKey: .cc1Min) ?? 0
        cc1Max = try c.decodeIfPresent(Double.self, forKey: .cc1Max) ?? 1
        aftertouchEnabled = try c.decodeIfPresent(Bool.self, forKey: .aftertouchEnabled) ?? false
        expressionMin = try c.decodeIfPresent(Double.self, forKey: .expressionMin) ?? 0
        expressionMax = try c.decodeIfPresent(Double.self, forKey: .expressionMax) ?? 1
        pitchBendSemitones = try c.decodeIfPresent(Int.self, forKey: .pitchBendSemitones) ?? 2
        pitchBendInverted = try c.decodeIfPresent(Bool.self, forKey: .pitchBendInverted) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sustainEnabled, forKey: .sustainEnabled)
        try c.encode(cc1Min, forKey: .cc1Min)
        try c.encode(cc1Max, forKey: .cc1Max)
        try c.encode(aftertouchEnabled, forKey: .aftertouchEnabled)
        try c.encode(expressionMin, forKey: .expressionMin)
        try c.encode(expressionMax, forKey: .expressionMax)
        try c.encode(pitchBendSemitones, forKey: .pitchBendSemitones)
        try c.encode(pitchBendInverted, forKey: .pitchBendInverted)
    }

    public func validate() throws {
        for v in [cc1Min, cc1Max, expressionMin, expressionMax] {
            guard v.isFinite, (0...1).contains(v) else { throw ModelError.invalid }
        }
        guard cc1Min <= cc1Max, expressionMin <= expressionMax,
              (0...24).contains(pitchBendSemitones) else { throw ModelError.invalid }
    }
}

// MARK: - Envelopes, filters, modulation, macros

public struct Envelope: Codable, Equatable {
    public var attackMs: Double = 5
    public var decayMs: Double = 100
    public var sustain: Double = 0.8
    public var releaseMs: Double = 200

    enum CodingKeys: String, CodingKey { case attackMs, decayMs, sustain, releaseMs }

    public init(attackMs: Double = 5, decayMs: Double = 100, sustain: Double = 0.8, releaseMs: Double = 200) {
        self.attackMs = attackMs; self.decayMs = decayMs; self.sustain = sustain; self.releaseMs = releaseMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["attackMs", "decayMs", "sustain", "releaseMs"], context: "envelope")
        attackMs = try c.decodeIfPresent(Double.self, forKey: .attackMs) ?? 5
        decayMs = try c.decodeIfPresent(Double.self, forKey: .decayMs) ?? 100
        sustain = try c.decodeIfPresent(Double.self, forKey: .sustain) ?? 0.8
        releaseMs = try c.decodeIfPresent(Double.self, forKey: .releaseMs) ?? 200
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(attackMs, forKey: .attackMs)
        try c.encode(decayMs, forKey: .decayMs)
        try c.encode(sustain, forKey: .sustain)
        try c.encode(releaseMs, forKey: .releaseMs)
    }

    public func validate() throws {
        guard attackMs.isFinite, decayMs.isFinite, sustain.isFinite, releaseMs.isFinite,
              (0...20000).contains(attackMs), (0...20000).contains(decayMs),
              (0...1).contains(sustain), (0...60000).contains(releaseMs) else {
            throw ModelError.invalid
        }
    }
}

public struct FilterSpec: Codable, Equatable {
    public var minCutoffHz: Double = 20000
    public var maxCutoffHz: Double = 20000
    public var resonance: Double = 0

    enum CodingKeys: String, CodingKey { case minCutoffHz, maxCutoffHz, resonance }

    public init(minCutoffHz: Double = 20000, maxCutoffHz: Double = 20000, resonance: Double = 0) {
        self.minCutoffHz = minCutoffHz; self.maxCutoffHz = maxCutoffHz; self.resonance = resonance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["minCutoffHz", "maxCutoffHz", "resonance"], context: "filter")
        minCutoffHz = try c.decodeIfPresent(Double.self, forKey: .minCutoffHz) ?? 20000
        maxCutoffHz = try c.decodeIfPresent(Double.self, forKey: .maxCutoffHz) ?? 20000
        resonance = try c.decodeIfPresent(Double.self, forKey: .resonance) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(minCutoffHz, forKey: .minCutoffHz)
        try c.encode(maxCutoffHz, forKey: .maxCutoffHz)
        try c.encode(resonance, forKey: .resonance)
    }

    public func validate() throws {
        guard minCutoffHz.isFinite, maxCutoffHz.isFinite, resonance.isFinite,
              (20...22050).contains(minCutoffHz), (20...22050).contains(maxCutoffHz),
              minCutoffHz <= maxCutoffHz, (0...1).contains(resonance) else {
            throw ModelError.invalid
        }
    }
}

public struct MacroTarget: Codable, Equatable {
    public var slot: String? = nil
    public var processor: String
    public var parameter: String
    public var min: Double
    public var max: Double
    public var inverted: Bool = false

    enum CodingKeys: String, CodingKey { case processor, parameter, min, max, inverted, slot }

    public init(processor: String, parameter: String, min: Double, max: Double, inverted: Bool = false, slot: String? = nil) {
        self.slot = slot
        self.processor = processor; self.parameter = parameter
        self.min = min; self.max = max; self.inverted = inverted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["processor", "parameter", "min", "max", "inverted", "slot"], context: "macroTarget")
        slot = try c.decodeIfPresent(String.self, forKey: .slot)
        processor = try c.decode(String.self, forKey: .processor)
        parameter = try c.decode(String.self, forKey: .parameter)
        min = try c.decode(Double.self, forKey: .min)
        max = try c.decode(Double.self, forKey: .max)
        inverted = try c.decodeIfPresent(Bool.self, forKey: .inverted) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(slot, forKey: .slot)
        try c.encode(processor, forKey: .processor)
        try c.encode(parameter, forKey: .parameter)
        try c.encode(min, forKey: .min)
        try c.encode(max, forKey: .max)
        try c.encode(inverted, forKey: .inverted)
    }

    public func validate() throws {
        guard slot.map({ ["midi", "compressor", "eq", "fx1", "fx2", "fx3"].contains($0) }) ?? true,
              !processor.isEmpty, processor.count <= 128,
              !parameter.isEmpty, parameter.count <= 128,
              min.isFinite, max.isFinite, min <= max else { throw ModelError.invalid }
    }
}

public struct Macro: Codable, Equatable {
    public var name: String
    public var targets: [MacroTarget]

    enum CodingKeys: String, CodingKey { case name, targets }

    public init(name: String, targets: [MacroTarget]) { self.name = name; self.targets = targets }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder, allowed: ["name", "targets"], context: "macro")
        name = try c.decode(String.self, forKey: .name)
        targets = try c.decode([MacroTarget].self, forKey: .targets)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(targets, forKey: .targets)
    }

    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 64,
              !targets.isEmpty, targets.count <= 32 else { throw ModelError.invalid }
        for t in targets { try t.validate() }
    }
}

// MARK: - Processors and pipeline

/// A processor definition. `identifier` names the algorithm family
/// (for example `comp.opto.v1`); `version` is the processor revision.
/// `bypass` is stored (not just editor state) and `smoothingMs` declares the
/// control-smoothing policy so parameter jumps cannot click.
public struct Processor: Codable, Equatable {
    public var identifier: String
    public var parameters: [String: Double]
    public var version: String = "1"
    public var bypass: Bool = false
    public var smoothingMs: Double = 20
    public var units: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case identifier, parameters, version, bypass, smoothingMs, units
    }

    public init(identifier: String, parameters: [String: Double], version: String = "1",
         bypass: Bool = false, smoothingMs: Double = 20, units: [String: String] = [:]) {
        self.identifier = identifier; self.parameters = parameters
        self.version = version; self.bypass = bypass
        self.smoothingMs = smoothingMs; self.units = units
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["identifier", "parameters", "version", "bypass", "smoothingMs", "units"],
                       context: "processor")
        identifier = try c.decode(String.self, forKey: .identifier)
        parameters = try c.decode([String: Double].self, forKey: .parameters)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1"
        bypass = try c.decodeIfPresent(Bool.self, forKey: .bypass) ?? false
        smoothingMs = try c.decodeIfPresent(Double.self, forKey: .smoothingMs) ?? 20
        units = try c.decodeIfPresent([String: String].self, forKey: .units) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(identifier, forKey: .identifier)
        try c.encode(parameters, forKey: .parameters)
        try c.encode(version, forKey: .version)
        try c.encode(bypass, forKey: .bypass)
        try c.encode(smoothingMs, forKey: .smoothingMs)
        try c.encode(units, forKey: .units)
    }

    /// Provisional per-family parameter bounds. These are admission gates,
    /// not sonic-equivalence claims; device qualification owns the numbers.
    public static func bounds(for identifier: String) -> [String: ClosedRange<Double>] {
        switch identifier {
        case "bypass.v1": return [:]
        case "comp.opto.v1", "comp.clean.v1", "comp.vca.v1", "comp.fet.v1", "comp.bus.v1":
            return ["thresholdDb": (-60.0)...0.0, "ratio": 1.0...20.0, "attackMs": 0.1...500.0,
                    "releaseMs": 10.0...2000.0, "makeupDb": 0.0...24.0, "mix": 0.0...1.0,
                    "inputDb": (-24.0)...24.0, "outputDb": (-24.0)...24.0]
        case "eq.8band.v1":
            return ["lowCutHz": 20.0...500.0, "highCutHz": 2000.0...22050.0, "q": 0.1...12.0]
        case "midi.octave.v1": return ["shift": (-2.0)...2.0]
        case "midi.arp.v1": return ["rateHz": 0.25...20.0, "gate": 0.05...1.0, "octaves": 1.0...4.0]
        case "midi.chord.v1", "midi.seq.v1": return [:]
        default:
            // Unknown families: accept finite values within a wide bound so
            // future processors can be recorded without silent truncation,
            // but never accept non-finite values.
            return [:]
        }
    }

    public func parameterRange(_ key: String) -> ClosedRange<Double>? {
        if let range = Self.bounds(for: identifier)[key] { return range }
        if identifier == "eq.8band.v1" {
            if key.hasSuffix("GainDb") { return -24...24 }
            if key.hasSuffix("FreqHz") { return 20...22050 }
            if key.hasSuffix("Q") { return 0.1...12 }
        }
        return nil
    }

    public func parameterUnit(_ key: String) -> String? {
        guard parameterRange(key) != nil else { return nil }
        if key.hasSuffix("Db") { return "dB" }
        if key.hasSuffix("Ms") { return "ms" }
        if key.hasSuffix("Hz") { return "Hz" }
        if key == "ratio" { return "ratio" }
        if key == "q" || key.hasSuffix("Q") { return "Q" }
        if key == "shift" || key == "octaves" { return "octaves" }
        return "normalized"
    }

    public func validate() throws {
        guard !identifier.isEmpty, identifier.count <= 128,
              !version.isEmpty, version.count <= 32,
              parameters.count <= 256, units.count <= 256,
              smoothingMs.isFinite, (0...500).contains(smoothingMs) else {
            throw ModelError.invalid
        }
        guard parameters.values.allSatisfy(\.isFinite) else { throw ModelError.invalid }
        for (k, v) in parameters {
            guard !k.isEmpty, k.count <= 128 else { throw ModelError.invalid }
            _ = v
        }
        for (k, u) in units {
            guard parameters.keys.contains(k), !u.isEmpty, u.count <= 16,
                  parameterUnit(k).map({ $0 == u }) ?? true else {
                throw ModelError.invalid
            }
        }
        if identifier == "bypass.v1" {
            guard parameters.isEmpty else { throw ModelError.invalid }
            return
        }
        let known = !Self.bounds(for: identifier).isEmpty
        for (key, value) in parameters {
            if let range = parameterRange(key) {
                guard range.contains(value) else { throw ModelError.invalid }
            } else if known {
                throw ModelError.invalid // A typo must not silently bypass a known algorithm's bounds.
            }
        }
        if identifier == "midi.octave.v1", let shift = parameters["shift"] {
            guard shift.rounded() == shift else { throw ModelError.invalid }
        }
        // EQ-style gain/frequency guardrails apply even to future eq families.
        if identifier.hasPrefix("eq.") {
            for (k, v) in parameters {
                if k.hasSuffix("GainDb") { guard (-24...24).contains(v) else { throw ModelError.invalid } }
                if k.hasSuffix("FreqHz") || k.hasSuffix("Hz") { guard (20...22050).contains(v) else { throw ModelError.invalid } }
            }
        }
    }
}

public struct Pipeline: Codable, Equatable {
    public var midiEffect: Processor?
    public var compressor: Processor
    public var eq: Processor
    public var effects: [Processor?]
    public var transpose: Int = 0

    enum CodingKeys: String, CodingKey { case midiEffect, compressor, eq, effects, transpose }

    public init(midiEffect: Processor? = nil, compressor: Processor, eq: Processor,
         effects: [Processor?], transpose: Int = 0) {
        self.midiEffect = midiEffect; self.compressor = compressor
        self.eq = eq; self.effects = effects; self.transpose = transpose
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["midiEffect", "compressor", "eq", "effects", "transpose"],
                       context: "pipeline")
        midiEffect = try c.decodeIfPresent(Processor.self, forKey: .midiEffect)
        compressor = try c.decode(Processor.self, forKey: .compressor)
        eq = try c.decode(Processor.self, forKey: .eq)
        effects = try c.decode([Processor?].self, forKey: .effects)
        transpose = try c.decodeIfPresent(Int.self, forKey: .transpose) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(midiEffect, forKey: .midiEffect)
        try c.encode(compressor, forKey: .compressor)
        try c.encode(eq, forKey: .eq)
        try c.encode(effects, forKey: .effects)
        try c.encode(transpose, forKey: .transpose)
    }

    public func validate() throws {
        guard effects.count == 3, (-24...24).contains(transpose),
              compressor.identifier == "bypass.v1" || compressor.identifier.hasPrefix("comp."),
              eq.identifier == "bypass.v1" || eq.identifier.hasPrefix("eq.") else {
            throw ModelError.invalid
        }
        try midiEffect?.validate()
        try compressor.validate()
        try eq.validate()
        for effect in effects { try effect?.validate() }
        // MIDI families may only appear in the MIDI slot.
        if let midi = midiEffect {
            guard midi.identifier.hasPrefix("midi.") || midi.identifier == "bypass.v1" else {
                throw ModelError.invalid
            }
        }
        for slot in effects.compactMap({ $0 }) {
            guard !slot.identifier.hasPrefix("midi.") else { throw ModelError.invalid }
        }
    }
}

// MARK: - Plugin descriptors

/// Installed-plugin identity. A `.ukpack` carrying only this descriptor is
/// plugin-required: the receiving device must have a compatible plugin
/// installed unless a separate native/captured representation exists.
public struct PluginDescriptor: Codable, Equatable {
    public var type: String = "aumu"
    public var kind: String // "auv3" or "macAU"
    public var manufacturer: String
    public var subtype: String
    public var version: String
    public var stateBlobSHA256: String?
    public var capabilities: [String] = []

    enum CodingKeys: String, CodingKey {
        case kind, manufacturer, subtype, version, stateBlobSHA256, capabilities, type
    }

    public init(kind: String, manufacturer: String, subtype: String, version: String,
         stateBlobSHA256: String? = nil, capabilities: [String] = [], type: String = "aumu") {
        self.type = type
        self.kind = kind; self.manufacturer = manufacturer; self.subtype = subtype
        self.version = version; self.stateBlobSHA256 = stateBlobSHA256
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["kind", "manufacturer", "subtype", "version", "stateBlobSHA256", "capabilities", "type"],
                       context: "plugin")
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "aumu"
        kind = try c.decode(String.self, forKey: .kind)
        manufacturer = try c.decode(String.self, forKey: .manufacturer)
        subtype = try c.decode(String.self, forKey: .subtype)
        version = try c.decode(String.self, forKey: .version)
        stateBlobSHA256 = try c.decodeIfPresent(String.self, forKey: .stateBlobSHA256)
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(kind, forKey: .kind)
        try c.encode(manufacturer, forKey: .manufacturer)
        try c.encode(subtype, forKey: .subtype)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(stateBlobSHA256, forKey: .stateBlobSHA256)
        try c.encode(capabilities, forKey: .capabilities)
    }

    public func validate() throws {
        func fourCC(_ value: String) -> Bool {
            value.utf8.count == 4 && value.utf8.allSatisfy { (32...126).contains($0) }
        }
        guard ["auv3", "macAU"].contains(kind), fourCC(type),
              fourCC(manufacturer), fourCC(subtype),
              !version.isEmpty, version.count <= 32,
              capabilities.count <= 64,
              capabilities.allSatisfy({ !$0.isEmpty && $0.count <= 64 }) else {
            throw ModelError.invalid
        }
        if let h = stateBlobSHA256 { guard requireHex64(h) else { throw ModelError.invalid } }
    }
}

// MARK: - Provenance, findings, instrument

public struct Provenance: Codable, Equatable {
    public var source: SourceKind
    public var sourceVersion: String?
    // Exact source bytes remain opaque; never silently normalize unknown source fields.
    public var sourceDocument: Data?
    public var sourceSHA256: String?
    public var permissionNote: String
    public var redistribution: String // "unknown", "privateOnly", "permitted"; not inferred from import success
    // Separate revisions for source behavior vs converted behavior.
    public var sourceRevision: String? = nil
    public var convertedRevision: String? = nil

    enum CodingKeys: String, CodingKey {
        case source, sourceVersion, sourceDocument, sourceSHA256,
             permissionNote, redistribution, sourceRevision, convertedRevision
    }

    public init(source: SourceKind, sourceVersion: String? = nil, sourceDocument: Data? = nil,
         sourceSHA256: String? = nil, permissionNote: String, redistribution: String,
         sourceRevision: String? = nil, convertedRevision: String? = nil) {
        self.source = source; self.sourceVersion = sourceVersion
        self.sourceDocument = sourceDocument; self.sourceSHA256 = sourceSHA256
        self.permissionNote = permissionNote; self.redistribution = redistribution
        self.sourceRevision = sourceRevision; self.convertedRevision = convertedRevision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["source", "sourceVersion", "sourceDocument", "sourceSHA256",
                                 "permissionNote", "redistribution", "sourceRevision", "convertedRevision"],
                       context: "provenance")
        source = try c.decode(SourceKind.self, forKey: .source)
        sourceVersion = try c.decodeIfPresent(String.self, forKey: .sourceVersion)
        sourceDocument = try c.decodeIfPresent(Data.self, forKey: .sourceDocument)
        sourceSHA256 = try c.decodeIfPresent(String.self, forKey: .sourceSHA256)
        permissionNote = try c.decode(String.self, forKey: .permissionNote)
        redistribution = try c.decode(String.self, forKey: .redistribution)
        sourceRevision = try c.decodeIfPresent(String.self, forKey: .sourceRevision)
        convertedRevision = try c.decodeIfPresent(String.self, forKey: .convertedRevision)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(sourceVersion, forKey: .sourceVersion)
        try c.encodeIfPresent(sourceDocument, forKey: .sourceDocument)
        try c.encodeIfPresent(sourceSHA256, forKey: .sourceSHA256)
        try c.encode(permissionNote, forKey: .permissionNote)
        try c.encode(redistribution, forKey: .redistribution)
        try c.encodeIfPresent(sourceRevision, forKey: .sourceRevision)
        try c.encodeIfPresent(convertedRevision, forKey: .convertedRevision)
    }

    public func validate() throws {
        guard ["unknown", "privateOnly", "permitted"].contains(redistribution),
              !permissionNote.isEmpty, permissionNote.count <= 2000 else {
            throw ModelError.invalid
        }
        if let v = sourceVersion { guard !v.isEmpty, v.count <= 64 else { throw ModelError.invalid } }
        if let h = sourceSHA256 { guard requireHex64(h) else { throw ModelError.invalid } }
        for r in [sourceRevision, convertedRevision].compactMap({ $0 }) {
            guard !r.isEmpty, r.count <= 64 else { throw ModelError.invalid }
        }
        if let doc = sourceDocument {
            guard doc.count <= 64 * 1024 * 1024 else { throw ModelError.invalid }
        }
        // Permission metadata is not permission enforcement. Export/share policy
        // and source-blob inclusion are handled separately by package admission.
    }

    /// Verifies exact source bytes against the recorded hash when both are
    /// present. Absent bytes or absent hash is not proof of anything — the
    /// caller must treat it as unverified, not as a pass.
    public func verifySourceDocumentHash() throws {
        guard let doc = sourceDocument, let hex = sourceSHA256 else { return }
        guard SHA256.hex(doc) == hex else { throw ModelError.invalid }
    }
}

public struct Finding: Codable, Equatable {
    public var feature: String
    public var disposition: String
    public var explanation: String
    public var evidence: String?

    enum CodingKeys: String, CodingKey { case feature, disposition, explanation, evidence }

    public static let allowedDispositions: Set<String> = [
        "supported", "approximated", "captured", "requiresPlugin",
        "requiresCapture", "missing", "unsupported"
    ]

    public init(feature: String, disposition: String, explanation: String, evidence: String? = nil) {
        self.feature = feature; self.disposition = disposition
        self.explanation = explanation; self.evidence = evidence
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["feature", "disposition", "explanation", "evidence"],
                       context: "finding")
        feature = try c.decode(String.self, forKey: .feature)
        disposition = try c.decode(String.self, forKey: .disposition)
        explanation = try c.decode(String.self, forKey: .explanation)
        evidence = try c.decodeIfPresent(String.self, forKey: .evidence)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(feature, forKey: .feature)
        try c.encode(disposition, forKey: .disposition)
        try c.encode(explanation, forKey: .explanation)
        try c.encodeIfPresent(evidence, forKey: .evidence)
    }

    public func validate() throws {
        guard !feature.isEmpty, feature.count <= 128,
              Self.allowedDispositions.contains(disposition),
              !explanation.isEmpty, explanation.count <= 2000 else {
            throw ModelError.invalid
        }
        if let e = evidence { guard !e.isEmpty, e.count <= 500 else { throw ModelError.invalid } }
    }
}

public struct Instrument: Codable, Equatable {
    public var version: Int
    public var id: UUID
    public var name: String
    public var representation: Representation
    public var provenance: Provenance
    public var assets: [Asset]
    public var zones: [Zone]
    public var pipeline: Pipeline
    public var findings: [Finding]
    // F03 additions; defaulted so v1 fixtures still decode.
    public var instrumentType: InstrumentType = .multisampler
    public var controllers: ControllerMap = ControllerMap()
    public var envelope: Envelope = Envelope()
    public var filter: FilterSpec = FilterSpec()
    public var macros: [Macro] = []
    public var plugin: PluginDescriptor? = nil
    /// Forward-compat extensions: unknown future payloads must land here
    /// verbatim (raw JSON text per key) instead of being dropped or silently
    /// promoted. Empty by default.
    public var extensions: [String: String] = [:]
    public var requiredCapabilities: [String] = []
    public var nativeEngine: String? = nil

    enum CodingKeys: String, CodingKey {
        case version, id, name, representation, provenance, assets, zones,
             pipeline, findings, instrumentType, controllers, envelope,
             filter, macros, plugin, extensions, requiredCapabilities, nativeEngine
    }

    public init(version: Int, id: UUID, name: String, representation: Representation,
         provenance: Provenance, assets: [Asset], zones: [Zone], pipeline: Pipeline,
         findings: [Finding], instrumentType: InstrumentType = .multisampler,
         controllers: ControllerMap = ControllerMap(), envelope: Envelope = Envelope(),
         filter: FilterSpec = FilterSpec(), macros: [Macro] = [],
         plugin: PluginDescriptor? = nil, extensions: [String: String] = [:],
         requiredCapabilities: [String] = [], nativeEngine: String? = nil) {
        self.version = version; self.id = id; self.name = name
        self.representation = representation; self.provenance = provenance
        self.assets = assets; self.zones = zones; self.pipeline = pipeline
        self.findings = findings; self.instrumentType = instrumentType
        self.controllers = controllers; self.envelope = envelope; self.filter = filter
        self.macros = macros; self.plugin = plugin; self.extensions = extensions
        self.requiredCapabilities = requiredCapabilities; self.nativeEngine = nativeEngine
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(decoder,
                       allowed: ["version", "id", "name", "representation", "provenance",
                                 "assets", "zones", "pipeline", "findings", "instrumentType",
                                 "controllers", "envelope", "filter", "macros", "plugin", "extensions",
                                 "requiredCapabilities", "nativeEngine"],
                       context: "instrument")
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        representation = try c.decode(Representation.self, forKey: .representation)
        provenance = try c.decode(Provenance.self, forKey: .provenance)
        assets = try c.decode([Asset].self, forKey: .assets)
        zones = try c.decode([Zone].self, forKey: .zones)
        pipeline = try c.decode(Pipeline.self, forKey: .pipeline)
        findings = try c.decode([Finding].self, forKey: .findings)
        instrumentType = try c.decodeIfPresent(InstrumentType.self, forKey: .instrumentType) ?? .multisampler
        controllers = try c.decodeIfPresent(ControllerMap.self, forKey: .controllers) ?? ControllerMap()
        envelope = try c.decodeIfPresent(Envelope.self, forKey: .envelope) ?? Envelope()
        filter = try c.decodeIfPresent(FilterSpec.self, forKey: .filter) ?? FilterSpec()
        macros = try c.decodeIfPresent([Macro].self, forKey: .macros) ?? []
        plugin = try c.decodeIfPresent(PluginDescriptor.self, forKey: .plugin)
        requiredCapabilities = try c.decodeIfPresent([String].self, forKey: .requiredCapabilities) ?? []
        nativeEngine = try c.decodeIfPresent(String.self, forKey: .nativeEngine)
        extensions = try c.decodeIfPresent([String: String].self, forKey: .extensions) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(representation, forKey: .representation)
        try c.encode(provenance, forKey: .provenance)
        try c.encode(assets, forKey: .assets)
        try c.encode(zones, forKey: .zones)
        try c.encode(pipeline, forKey: .pipeline)
        try c.encode(findings, forKey: .findings)
        try c.encode(instrumentType, forKey: .instrumentType)
        try c.encode(controllers, forKey: .controllers)
        try c.encode(envelope, forKey: .envelope)
        try c.encode(filter, forKey: .filter)
        try c.encode(macros, forKey: .macros)
        try c.encodeIfPresent(plugin, forKey: .plugin)
        try c.encode(extensions, forKey: .extensions)
        try c.encode(requiredCapabilities, forKey: .requiredCapabilities)
        try c.encodeIfPresent(nativeEngine, forKey: .nativeEngine)
    }

    // All callers use decodeValidated rather than bare Codable for admission.
    public static func decodeValidated(_ bytes: Data) throws -> Instrument {
        guard bytes.count <= 16 * 1024 * 1024 else { throw ModelError.invalid }
        try JSONAdmission.validate(bytes)
        struct Header: Decodable { var version: Int }
        let decoder = JSONDecoder()
        let header: Header
        do {
            header = try decoder.decode(Header.self, from: bytes)
        } catch {
            throw ModelError.invalid
        }
        guard header.version == 1 else { throw ModelError.unsupportedVersion }
        let value: Self
        do {
            value = try decoder.decode(Self.self, from: bytes)
        } catch let e as ModelError {
            throw e
        } catch {
            // Strict initializers already surface unknown fields as
            // ModelError; anything else is a malformed payload.
            throw ModelError.invalid
        }
        try value.validate()
        return value
    }

    public func validate() throws {
        guard version == 1 else { throw ModelError.unsupportedVersion }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 200,
              assets.count <= 4096, zones.count <= 65536, findings.count <= 4096,
              macros.count <= 16, extensions.count <= 64,
              requiredCapabilities.count <= 64,
              Set(requiredCapabilities).count == requiredCapabilities.count,
              requiredCapabilities.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              nativeEngine.map({ !$0.isEmpty && $0.utf8.count <= 128 }) ?? true,
              Set(assets.map(\.sha256)).count == assets.count,
              ["unknown", "privateOnly", "permitted"].contains(provenance.redistribution) else {
            throw ModelError.invalid
        }
        for (k, v) in extensions {
            guard !k.isEmpty, k.count <= 128, v.count <= 65536 else {
                throw ModelError.invalid
            }
            // Extension payloads must be retained verbatim JSON fragments.
            guard let data = v.data(using: .utf8),
                  (try? JSONAdmission.validate(data)) != nil,
                  (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else {
                throw ModelError.invalid
            }
        }
        try provenance.validate()
        try provenance.verifySourceDocumentHash()
        for asset in assets { try asset.validate() }
        let identities = Set(assets.map(\.sha256))
        for zone in zones {
            try zone.validate()
            guard identities.contains(zone.asset) else { throw ModelError.invalid }
        }
        try controllers.validate()
        try envelope.validate()
        try filter.validate()
        try pipeline.validate()
        for macro in macros { try macro.validate() }
        let slots: [(String, Processor?)] = [
            ("midi", pipeline.midiEffect), ("compressor", pipeline.compressor), ("eq", pipeline.eq)
        ] + pipeline.effects.enumerated().map { ("fx\($0.offset + 1)", $0.element) }
        for macro in macros {
            for target in macro.targets {
                let matches = slots.filter { slot, processor in
                    processor?.identifier == target.processor && (target.slot == nil || slot == target.slot)
                }.compactMap { $0.1 }
                guard matches.count == 1, let processor = matches.first,
                      processor.parameters[target.parameter] != nil || processor.parameterRange(target.parameter) != nil else {
                    throw ModelError.invalid
                }
                if let range = processor.parameterRange(target.parameter) {
                    guard range.contains(target.min), range.contains(target.max) else { throw ModelError.invalid }
                }
            }
        }
        if let plugin = plugin { try plugin.validate() }
        for finding in findings { try finding.validate() }

        // Type/representation consistency: plugin instruments need a plugin
        // descriptor; native multisamplers must not claim a plugin identity.
        switch instrumentType {
        case .plugin:
            guard nativeEngine == nil, zones.isEmpty,
                  representation == .unsupported || (plugin != nil && representation == .pluginRequired) else { throw ModelError.invalid }
        case .externalMIDI:
            let audio = [pipeline.compressor, pipeline.eq] + pipeline.effects.compactMap { $0 }
            guard [.externalMIDI, .unsupported].contains(representation), plugin == nil, nativeEngine == nil, zones.isEmpty,
                  representation == .unsupported || audio.allSatisfy({ $0.identifier == "bypass.v1" || $0.bypass }) else { throw ModelError.invalid }
        case .multisampler, .synthesizer:
            guard plugin == nil else { throw ModelError.invalid }
            if instrumentType == .synthesizer && representation != .unsupported {
                guard nativeEngine != nil else { throw ModelError.invalid }
            }
        }
        switch representation {
        case .pluginRequired:
            guard plugin != nil, instrumentType == .plugin else { throw ModelError.invalid }
        case .externalMIDI:
            guard instrumentType == .externalMIDI else { throw ModelError.invalid }
        case .captured:
            guard instrumentType == .multisampler else { throw ModelError.invalid }
        case .nativeVerified, .approximation, .unsupported:
            break
        }

        // A verification label must point to evidence; this cannot verify that evidence itself.
        if representation == .nativeVerified {
            guard !findings.isEmpty, findings.allSatisfy({ $0.disposition == "supported" && $0.evidence?.isEmpty == false }) else {
                throw ModelError.invalid
            }
        }
        // Unsupported essentials must be reported, never silent.
        if representation == .unsupported {
            guard findings.contains(where: { $0.disposition == "unsupported" || $0.disposition == "missing" }) else {
                throw ModelError.invalid
            }
        }
    }

    /// Canonical-content fingerprint: stable UUID is identity; this hash
    /// identifies the revision's content. Uses sorted-key JSON over the
    /// semantic fields (excludes whitespace/order artifacts). Manifests must
    /// define their own canonical encoding before using this as a revision
    /// fingerprint; this is the provisional model-level computation.
    public func encodedValidated() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(self)
        guard bytes.count <= 16 * 1024 * 1024 else { throw ModelError.invalid }
        return bytes
    }

    public func contentFingerprint() throws -> String {
        SHA256.hex(try encodedValidated())
    }

    /// Admission and execution are separate: callers supply verified local capabilities.
    /// An empty context never treats missing samples, engines or plugins as installed.
    public func playability(in context: PlaybackContext = PlaybackContext()) -> Playability {
        guard (try? validate()) != nil, representation != .unsupported else { return .unplayable }
        if findings.contains(where: { ["missing", "unsupported"].contains($0.disposition) }) { return .unplayable }
        let requirements = Set(requiredCapabilities + (plugin?.capabilities ?? []))
        guard requirements.isSubset(of: context.capabilities) else { return .requiresCapabilities }
        let processors = ([pipeline.midiEffect, pipeline.compressor, pipeline.eq] + pipeline.effects).compactMap { $0 }
        for processor in processors where processor.identifier != "bypass.v1" && !processor.bypass {
            guard context.processors.contains(ProcessorIdentity(identifier: processor.identifier, version: processor.version)) else { return .requiresCapabilities }
        }
        guard Set(assets.map(\.sha256)).isSubset(of: context.verifiedAssets) else { return .requiresAssets }
        if findings.contains(where: { $0.disposition == "requiresCapture" }) { return .requiresCapture }
        if plugin == nil && findings.contains(where: { $0.disposition == "requiresPlugin" }) { return .requiresPlugin }
        switch instrumentType {
        case .plugin:
            guard let plugin = plugin, context.plugins.contains(plugin.identity) else { return .requiresPlugin }
            if let state = plugin.stateBlobSHA256, !context.verifiedPluginStates.contains(state) { return .requiresAssets }
            return .playablePlugin
        case .externalMIDI:
            return context.externalMIDIDestinationAvailable ? .playableExternalMIDI : .requiresExternalMIDI
        case .multisampler, .synthesizer:
            guard !zones.isEmpty || instrumentType == .synthesizer else { return .requiresAssets }
            let engine = nativeEngine ?? "multisampler.v1"
            guard context.nativeEngines.contains(engine) else { return .requiresCapabilities }
            return .playableNative
        }
    }
}

public struct PluginIdentity: Hashable {
    public init(kind: String, type: String, manufacturer: String, subtype: String, version: String) {
        self.kind = kind; self.type = type; self.manufacturer = manufacturer
        self.subtype = subtype; self.version = version
    }
    public var kind: String
    public var type: String
    public var manufacturer: String
    public var subtype: String
    public var version: String
}

public extension PluginDescriptor {
    var identity: PluginIdentity {
        PluginIdentity(kind: kind, type: type, manufacturer: manufacturer, subtype: subtype, version: version)
    }
}

/// Supplied by the runtime after actual asset/plugin/engine checks; never persisted as proof.
public struct PlaybackContext {
    public init(verifiedAssets: Set<String> = [], verifiedPluginStates: Set<String> = [],
                plugins: Set<PluginIdentity> = [], nativeEngines: Set<String> = [],
                processors: Set<ProcessorIdentity> = [], capabilities: Set<String> = [],
                externalMIDIDestinationAvailable: Bool = false) {
        self.verifiedAssets = verifiedAssets; self.verifiedPluginStates = verifiedPluginStates
        self.plugins = plugins; self.nativeEngines = nativeEngines; self.processors = processors
        self.capabilities = capabilities; self.externalMIDIDestinationAvailable = externalMIDIDestinationAvailable
    }
    public var verifiedAssets: Set<String> = []
    public var verifiedPluginStates: Set<String> = []
    public var plugins: Set<PluginIdentity> = []
    public var nativeEngines: Set<String> = []
    public var processors: Set<ProcessorIdentity> = []
    public var capabilities: Set<String> = []
    public var externalMIDIDestinationAvailable = false
}

public struct ProcessorIdentity: Hashable {
    public var identifier: String
    public var version: String
    public init(identifier: String, version: String) {
        self.identifier = identifier; self.version = version
    }
}
