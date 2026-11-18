import Foundation

// Review prototype. No runtime, filesystem, archive extraction or playback dependencies.
enum ModelError: Error { case unsupportedVersion, invalid }
enum SourceKind: String, Codable { case native, mainStage, ableton, nord, audioUnit, sample }
enum Representation: String, Codable { case nativeVerified, approximation, captured, pluginRequired, externalMIDI, unsupported }
struct Asset: Codable, Equatable {
    var sha256: String
    var byteCount: Int
    var path: String
    func validate() throws {
        guard sha256.count == 64, sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }), byteCount >= 0,
              path == "samples/\(sha256).wav" else { throw ModelError.invalid }
    }
}
struct Zone: Codable, Equatable {
    var asset: String
    var root: Int
    var low: Int
    var high: Int
    var velocityLow: Int
    var velocityHigh: Int
    // Frame indices use [start, end); nil loop means no loop.
    var start: Int
    var end: Int
    var loopStart: Int?
    var loopEnd: Int?
    var tuningCents: Double
    func validate() throws {
        guard (0...127).contains(root), (0...127).contains(low), (low...127).contains(high),
              (1...127).contains(velocityLow), (velocityLow...127).contains(velocityHigh),
              start >= 0, end > start, tuningCents.isFinite else { throw ModelError.invalid }
        switch (loopStart, loopEnd) {
        case (nil, nil): break
        case let (a?, b?) where a >= start && b > a && b <= end: break
        default: throw ModelError.invalid
        }
    }
}
struct Processor: Codable, Equatable {
    var identifier: String
    var parameters: [String: Double]
    func validate() throws {
        guard !identifier.isEmpty, parameters.count <= 256, parameters.values.allSatisfy(\.isFinite) else { throw ModelError.invalid }
    }
}
struct Pipeline: Codable, Equatable {
    var midiEffect: Processor?
    var compressor: Processor
    var eq: Processor
    var effects: [Processor?]
    func validate() throws {
        guard effects.count == 3 else { throw ModelError.invalid }
        try midiEffect?.validate(); try compressor.validate(); try eq.validate()
        for effect in effects { try effect?.validate() }
    }
}
struct Provenance: Codable, Equatable {
    var source: SourceKind
    var sourceVersion: String?
    // Exact source bytes remain opaque; never silently normalize unknown source fields.
    var sourceDocument: Data?
    var sourceSHA256: String?
    var permissionNote: String
    var redistribution: String // "unknown", "privateOnly", "permitted"; not inferred from import success
}
struct Finding: Codable, Equatable {
    var feature: String
    var disposition: String
    var explanation: String
    var evidence: String?
}
struct Instrument: Codable, Equatable {
    var version: Int
    var id: UUID
    var name: String
    var representation: Representation
    var provenance: Provenance
    var assets: [Asset]
    var zones: [Zone]
    var pipeline: Pipeline
    var findings: [Finding]

    // All callers use decodeValidated rather than bare Codable for admission.
    static func decodeValidated(_ bytes: Data) throws -> Instrument {
        guard bytes.count <= 16 * 1024 * 1024 else { throw ModelError.invalid }
        struct Header: Decodable { var version: Int }
        let decoder = JSONDecoder()
        guard try decoder.decode(Header.self, from: bytes).version == 1 else { throw ModelError.unsupportedVersion }
        let value = try decoder.decode(Self.self, from: bytes)
        try value.validate()
        return value
    }
    func validate() throws {
        guard version == 1 else { throw ModelError.unsupportedVersion }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 200,
              assets.count <= 4096, zones.count <= 65536, findings.count <= 4096,
              Set(assets.map(\.sha256)).count == assets.count,
              ["unknown", "privateOnly", "permitted"].contains(provenance.redistribution) else { throw ModelError.invalid }
        for asset in assets { try asset.validate() }
        let identities = Set(assets.map(\.sha256))
        for zone in zones { try zone.validate(); guard identities.contains(zone.asset) else { throw ModelError.invalid } }
        try pipeline.validate()
        // A verification label must point to evidence; this cannot verify that evidence itself.
        if representation == .nativeVerified {
            guard !findings.isEmpty, findings.allSatisfy({ $0.evidence?.isEmpty == false }) else { throw ModelError.invalid }
        }
    }
}
