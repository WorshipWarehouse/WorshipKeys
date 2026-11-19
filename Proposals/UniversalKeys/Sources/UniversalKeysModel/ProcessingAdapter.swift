import Foundation

// Universal Worship Keys processing adapter — F07 review prototype.
// Foundation-only contract for the canonical instrument processing chain:
// one MIDI effect, dedicated compressor, dedicated EQ and exactly three
// ordered audio slots, across sampler, hosted-AU and external-MIDI
// endpoints. Covers saved-order compatibility (the fixed compressor-after-EQ
// era), endpoint ownership rules, MainStage-style shaping retention (#112)
// and three-slot overflow selection. This performs no audio rendering and
// claims no sonic equivalence; processor internals (especially hosted
// plug-ins) remain opaque. See Docs/NATIVE-SOUND-ORDER.md and
// Docs/UNIVERSAL-KEYS-FOUNDATION.md.
//
// Canonical order (host-managed stages around the instrument):
//   range/velocity gate → transpose → MIDI FX (0–1) → instrument →
//   sampler gain/envelope/filter → compressor → EQ →
//   audio FX 1 → audio FX 2 → audio FX 3 → pan/fader → output protection.

enum ProcessingAdapter {
    /// Canonical host stage order. Names are stable identifiers, not UI labels.
    static let canonicalStages: [String] = [
        "rangeVelocityGate", "transpose", "midiEffect", "instrument",
        "samplerGainEnvelopeFilter", "compressor", "eq",
        "audioFX1", "audioFX2", "audioFX3",
        "panFader", "outputProtection"
    ]

    /// The legacy saved order from the compressor-after-EQ era: identical
    /// stage set, but `eq` runs before `compressor`, so an EQ boost could
    /// push the detector past its threshold.
    static let legacyCompAfterEQSStages: [String] = [
        "rangeVelocityGate", "transpose", "midiEffect", "instrument",
        "samplerGainEnvelopeFilter", "eq", "compressor",
        "audioFX1", "audioFX2", "audioFX3",
        "panFader", "outputProtection"
    ]
}

enum SavedOrderOutcome: String, Equatable {
    case canonical
    case normalizedFromLegacy
}

struct NormalizedOrder: Equatable {
    var stages: [String]
    var outcome: SavedOrderOutcome
    var findings: [Finding]
}

enum ProcessingOrderCompat {
    /// Admits a saved stage order. The canonical order passes through; the
    /// known legacy compressor-after-EQ order normalizes to canonical with
    /// an explicit approximation finding (values are never rewritten). Any
    /// other order — unknown stages, missing stages, reordered FX — is
    /// refused rather than silently flattened.
    static func normalize(_ stages: [String]) throws -> NormalizedOrder {
        guard !stages.isEmpty, stages.count <= 64,
              stages.allSatisfy({ !$0.isEmpty && $0.count <= 64 }) else {
            throw ModelError.invalid
        }
        if stages == ProcessingAdapter.canonicalStages {
            return NormalizedOrder(stages: stages, outcome: .canonical, findings: [])
        }
        if stages == ProcessingAdapter.legacyCompAfterEQSStages {
            return NormalizedOrder(
                stages: ProcessingAdapter.canonicalStages,
                outcome: .normalizedFromLegacy,
                findings: [Finding(
                    feature: "processing order",
                    disposition: "approximated",
                    explanation: "Saved order ran the compressor after the EQ, so an EQ boost could drive the detector past its threshold. Normalized to the canonical detector-before-EQ order without changing stored values; verify the sound before performing.",
                    evidence: nil)])
        }
        throw ModelError.invalid
    }
}

// MARK: - Endpoint ownership

enum EndpointKind: String, Equatable {
    case sampler
    case audioUnit
    case externalMIDI
}

enum EndpointValidation {
    /// Checks pipeline/envelope/filter ownership for one endpoint. Host
    /// stages around the instrument are validated; hosted plug-in internals
    /// are opaque and never claimed here. Violations throw; advisories are
    /// returned as findings.
    static func validate(pipeline: Pipeline, envelope: Envelope, filter: FilterSpec,
                         instrumentType: InstrumentType, representation: Representation,
                         plugin: PluginDescriptor?) throws -> [Finding] {
        try pipeline.validate()
        try envelope.validate()
        try filter.validate()

        switch endpointKind(instrumentType: instrumentType, representation: representation) {
        case .sampler:
            guard plugin == nil else { throw ModelError.invalid }
            guard representation == .nativeVerified || representation == .approximation ||
                    representation == .captured || representation == .unsupported else {
                throw ModelError.invalid
            }
            return [Finding(feature: "sampler endpoint", disposition: "supported",
                explanation: "Envelope, Mod Filter, dedicated compressor/EQ and three audio slots are host-owned stages around the sampler.",
                evidence: nil)]
        case .audioUnit:
            guard let plugin = plugin else { throw ModelError.invalid }
            try plugin.validate()
            guard representation == .pluginRequired || representation == .approximation ||
                    representation == .captured else {
                throw ModelError.invalid
            }
            // The hosted plug-in owns its amplitude envelope; a file that
            // stores non-default native envelope values over a plug-in is
            // claiming shaping it does not process.
            guard envelope == Envelope() else {
                throw ModelError.invalid
            }
            return [Finding(feature: "hosted Audio Unit endpoint", disposition: "supported",
                explanation: "Mod Filter, dedicated compressor/EQ and three audio slots are host stages; the plug-in (\(plugin.manufacturer) \(plugin.subtype)) owns its internal order and envelope.",
                evidence: nil)]
        case .externalMIDI:
            guard instrumentType == .externalMIDI, representation == .externalMIDI,
                  plugin == nil, envelope == Envelope(),
                  pipeline.compressor.identifier == "bypass.v1",
                  pipeline.eq.identifier == "bypass.v1",
                  pipeline.effects.allSatisfy({ $0 == nil || $0?.identifier == "bypass.v1" }) else {
                throw ModelError.invalid
            }
            return [Finding(feature: "external MIDI endpoint", disposition: "supported",
                explanation: "Performance data leaves the device; downstream audio processing is unavailable unless audio is actually returned, so audio stages stay bypassed.",
                evidence: nil)]
        }
    }

    static func endpointKind(instrumentType: InstrumentType,
                             representation: Representation) -> EndpointKind {
        if instrumentType == .externalMIDI || representation == .externalMIDI {
            return .externalMIDI
        }
        if instrumentType == .plugin || representation == .pluginRequired {
            return .audioUnit
        }
        return .sampler
    }
}

// MARK: - Source shaping retention (#112)

struct ShapingInput: Equatable {
    var key: String
    var archivedValue: String
}

struct ShapingMap: Equatable {
    /// Retained fields: archived spelling preserved, never translated.
    var retained: [String: String]
    var findings: [Finding]
    /// Keys reported by length and skipped (overlong key/value, over cap).
    var skipped: [String]
}

enum ShapingAdapter {
    /// Channel-scope fields already translated elsewhere; never re-reported.
    static let translatedKeys: Set<String> = ["Channel_filterSustainPedal"]

    /// Field names that look like sound shaping. Units and encodings are
    /// unknown, so matching fields are retained as data, not translated.
    static let shapingHints: [String] = [
        "attack", "decay", "sustain", "release",
        "cutoff", "resonance", "filter", "adsr", "envelope"
    ]

    static let maxRetained = 32
    static let maxStored = 64
    static let maxKeyLength = 96
    static let maxValueLength = 160

    /// Maps archived channel-scope fields: shaping-like fields are retained
    /// verbatim with their archived spelling, the destination's own envelope
    /// and Mod Filter values are never replaced, and limits keep one hostile
    /// document from invalidating the record.
    static func map(_ fields: [ShapingInput]) -> ShapingMap {
        var retained: [String: String] = [:]
        var findings: [Finding] = []
        var skipped: [String] = []
        var stored = 0

        for field in fields {
            guard stored < maxStored else {
                skipped.append("\(field.key): beyond stored-field limit; skipped")
                continue
            }
            stored += 1
            if translatedKeys.contains(field.key) { continue }
            guard field.key.count <= maxKeyLength else {
                skipped.append("key of length \(field.key.count): reported and skipped, not stored")
                continue
            }
            guard field.archivedValue.count <= maxValueLength else {
                skipped.append("\(field.key): value exceeds \(maxValueLength) characters; skipped, not truncated")
                continue
            }
            let folded = field.key.lowercased()
            guard shapingHints.contains(where: { folded.contains($0) }) else { continue }
            guard retained.count < maxRetained else {
                skipped.append("\(field.key): beyond retained-field limit; skipped")
                continue
            }
            retained[field.key] = field.archivedValue
            findings.append(Finding(
                feature: field.key,
                disposition: "missing",
                explanation: "\(field.key) = \(field.archivedValue): retained in the source record and not translated. The destination keeps its own envelope and Mod Filter values.",
                evidence: nil))
        }
        return ShapingMap(retained: retained, findings: findings, skipped: skipped)
    }
}

// MARK: - Three-slot overflow selection

struct SourceEffectCandidate: Equatable {
    var name: String
    /// Higher converts first when slots run out. Stable for ties.
    var importance: Int
    /// Nil when the source effect has no native translation.
    var processor: Processor?
    /// Names the required plug-in/host when there is no translation.
    var requiresPlugin: String?

    func validate() throws {
        guard !name.isEmpty, name.count <= 200,
              (0...100).contains(importance) else { throw ModelError.invalid }
        if let requiresPlugin = requiresPlugin {
            guard !requiresPlugin.isEmpty, requiresPlugin.count <= 200 else {
                throw ModelError.invalid
            }
        }
        try processor?.validate()
    }
}

struct SlotSelection: Equatable {
    /// Always exactly three entries; nil is an empty slot.
    var slots: [Processor?]
    var omitted: [Finding]
}

enum EffectSlotSelector {
    /// Fits source effects into exactly three ordered slots. Convertible
    /// effects fill slots by importance (stable for ties); anything else —
    /// no translation, or beyond the slot budget — becomes an explicit
    /// omission finding. Nothing is silently dropped or flattened.
    static func select(_ candidates: [SourceEffectCandidate]) throws -> SlotSelection {
        guard candidates.count <= 64 else { throw ModelError.invalid }
        for candidate in candidates { try candidate.validate() }

        var omitted: [Finding] = []
        var convertible: [(index: Int, candidate: SourceEffectCandidate)] = []
        for (index, candidate) in candidates.enumerated() {
            guard candidate.processor != nil else {
                if let plugin = candidate.requiresPlugin {
                    omitted.append(Finding(feature: candidate.name,
                        disposition: "requiresPlugin",
                        explanation: "\(candidate.name) has no native translation; playback needs \(plugin).",
                        evidence: nil))
                } else {
                    omitted.append(Finding(feature: candidate.name,
                        disposition: "missing",
                        explanation: "\(candidate.name) has no native translation and names no required plug-in; kept as an explicit omission.",
                        evidence: nil))
                }
                continue
            }
            convertible.append((index, candidate))
        }
        let ranked = convertible.sorted {
            if $0.candidate.importance != $1.candidate.importance {
                return $0.candidate.importance > $1.candidate.importance
            }
            return $0.index < $1.index
        }
        var slots: [Processor?] = []
        for position in 0..<3 {
            if position < ranked.count {
                slots.append(ranked[position].candidate.processor)
            } else {
                slots.append(nil)
            }
        }
        for entry in ranked.dropFirst(3) {
            omitted.append(Finding(feature: entry.candidate.name,
                disposition: "unsupported",
                explanation: "\(entry.candidate.name) is convertible but the three audio slots are full; omitted by slot budget, not flattened into another slot.",
                evidence: nil))
        }
        return SlotSelection(slots: slots, omitted: omitted)
    }
}
