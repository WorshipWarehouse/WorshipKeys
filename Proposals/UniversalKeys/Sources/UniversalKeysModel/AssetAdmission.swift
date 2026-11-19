import Foundation

// Universal Worship Keys asset admission — F04 review prototype.
// Foundation-only staging contract for `.ukpack`-style payloads. This is not
// a ZIP extractor, audio decoder or library store: it validates a manifest
// and its staged file bytes with streaming counters, verifies every hash and
// reference, enforces quotas/cancellation, and admits instruments through
// `Instrument.decodeValidated` without mutating the caller's library on
// failure (value semantics). Real ZIP traversal, filesystem staging and WAV
// decoding map onto these checks; see Docs/UNIVERSAL-KEYS-PACKAGE.md.

/// Provisional admission quotas from the package specification. Limits need
/// device qualification and UI reporting; the prototype enforces them on
/// staged byte counts, independently of any archive headers.
struct AdmissionLimits: Equatable {
    var maxJSONBytes: Int = 16 * 1024 * 1024
    var maxEntries: Int = 10_000
    var maxAssetBytes: Int = 4 * 1024 * 1024 * 1024 // 4 GiB per asset
    var maxTotalBytes: Int = 32 * 1024 * 1024 * 1024 // 32 GiB expanded
    var maxExpansionRatio: Double = 200 // expanded / compressed

    static let `default` = AdmissionLimits()
}

/// One manifest file-table row: exact uncompressed bytes, lowercase SHA-256,
/// media type and role. Hashes cover exact bytes; the manifest itself is
/// excluded from its own table.
struct PackageFileEntry: Codable, Equatable {
    var path: String
    var byteCount: Int
    var sha256: String
    var mediaType: String
    var role: String

    enum CodingKeys: String, CodingKey { case path, byteCount, sha256, mediaType, role }

    init(path: String, byteCount: Int, sha256: String, mediaType: String, role: String) {
        self.path = path; self.byteCount = byteCount; self.sha256 = sha256
        self.mediaType = mediaType; self.role = role
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["path", "byteCount", "sha256", "mediaType", "role"],
                       context: "entry")
        path = try c.decode(String.self, forKey: .path)
        byteCount = try c.decode(Int.self, forKey: .byteCount)
        sha256 = try c.decode(String.self, forKey: .sha256)
        mediaType = try c.decode(String.self, forKey: .mediaType)
        role = try c.decode(String.self, forKey: .role)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(byteCount, forKey: .byteCount)
        try c.encode(sha256, forKey: .sha256)
        try c.encode(mediaType, forKey: .mediaType)
        try c.encode(role, forKey: .role)
    }
}

struct PackageManifest: Codable, Equatable {
    var format: String
    var version: Int
    var packageID: UUID
    var requiredCapabilities: [String]
    var entries: [PackageFileEntry]
    /// Optional opaque extensions retained verbatim (raw JSON text per key).
    var extensions: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case format, version, packageID, requiredCapabilities, entries, extensions
    }

    static let knownCapabilities: Set<String> = ["wav-pcm", "instrument-v1", "plugin-descriptor-v1"]

    init(format: String, version: Int, packageID: UUID,
         requiredCapabilities: [String] = [], entries: [PackageFileEntry] = [],
         extensions: [String: String] = [:]) {
        self.format = format; self.version = version; self.packageID = packageID
        self.requiredCapabilities = requiredCapabilities; self.entries = entries
        self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["format", "version", "packageID", "requiredCapabilities", "entries", "extensions"],
                       context: "manifest")
        format = try c.decode(String.self, forKey: .format)
        version = try c.decode(Int.self, forKey: .version)
        packageID = try c.decode(UUID.self, forKey: .packageID)
        requiredCapabilities = try c.decodeIfPresent([String].self, forKey: .requiredCapabilities) ?? []
        entries = try c.decodeIfPresent([PackageFileEntry].self, forKey: .entries) ?? []
        extensions = try c.decodeIfPresent([String: String].self, forKey: .extensions) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(version, forKey: .version)
        try c.encode(packageID, forKey: .packageID)
        try c.encode(requiredCapabilities, forKey: .requiredCapabilities)
        try c.encode(entries, forKey: .entries)
        try c.encode(extensions, forKey: .extensions)
    }
}

/// In-memory library under admission. Value type: `admit` returns a new
/// library and never mutates its input, so quotas/cancellation/failure leave
/// the old library unchanged by construction.
struct StagedLibrary: Equatable {
    var instruments: [UUID: Instrument] = [:]
    var assets: [String: Data] = [:] // sha256 -> exact bytes
}

struct AdmissionResult: Equatable {
    var library: StagedLibrary
    var addedInstruments: Int
    var addedAssets: Int
    var skippedDuplicates: Int
}

enum AssetAdmission {
    /// Admits one staged package. `files` maps manifest-relative paths to
    /// exact staged bytes; `compressedBytes` is the archive byte count used
    /// for the expansion-ratio gate. `isCancelled` is polled at each
    /// boundary; cancellation throws and leaves `library` untouched.
    static func admit(manifestBytes: Data,
                      files: [String: Data],
                      compressedBytes: Int,
                      into library: StagedLibrary = StagedLibrary(),
                      limits: AdmissionLimits = .default,
                      isCancelled: () -> Bool = { false }) throws -> AdmissionResult {
        func checkCancelled() throws {
            if isCancelled() { throw ModelError.cancelled }
        }
        guard manifestBytes.count <= limits.maxJSONBytes else {
            throw ModelError.quotaExceeded("manifest \(manifestBytes.count) > \(limits.maxJSONBytes)")
        }
        try checkCancelled()
        // Version gate before payload decoding: unknown majors refused first.
        struct Header: Decodable { var version: Int; var format: String? }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: manifestBytes)
        } catch {
            throw ModelError.invalid
        }
        guard header.format == nil || header.format == "universal-keys-package" else {
            throw ModelError.invalid
        }
        guard header.version == 1 else { throw ModelError.unsupportedVersion }

        let manifest: PackageManifest
        do {
            manifest = try JSONDecoder().decode(PackageManifest.self, from: manifestBytes)
        } catch let e as ModelError {
            throw e
        } catch {
            throw ModelError.invalid
        }
        guard manifest.format == "universal-keys-package", manifest.version == 1 else {
            throw ModelError.invalid
        }
        // Unknown mandatory capabilities are refused with source untouched.
        for cap in manifest.requiredCapabilities {
            guard PackageManifest.knownCapabilities.contains(cap) else {
                throw ModelError.invalid
            }
        }
        for (k, v) in manifest.extensions {
            guard !k.isEmpty, k.count <= 128, v.count <= 65536,
                  let d = v.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: d)) != nil else {
                throw ModelError.invalid
            }
        }
        guard manifest.entries.count <= limits.maxEntries else {
            throw ModelError.quotaExceeded("entries \(manifest.entries.count) > \(limits.maxEntries)")
        }
        try checkCancelled()

        // Path security + duplicate/collision gates before touching bytes.
        var seenExact = Set<String>()
        var seenFolded = Set<String>()
        var totalExpanded = 0
        for entry in manifest.entries {
            try validateEntryPath(entry.path)
            guard seenExact.insert(entry.path).inserted else { throw ModelError.invalid }
            let folded = entry.path.lowercased()
            guard seenFolded.insert(folded).inserted else { throw ModelError.invalid }
            guard ["instrument", "sample", "manifest", "report", "provenance"].contains(entry.role) else {
                throw ModelError.invalid
            }
            guard entry.byteCount >= 0, entry.byteCount <= limits.maxAssetBytes,
                  requireHex64(entry.sha256) else { throw ModelError.invalid }
            totalExpanded += entry.byteCount
            guard totalExpanded <= limits.maxTotalBytes else {
                throw ModelError.quotaExceeded("total \(totalExpanded) > \(limits.maxTotalBytes)")
            }
        }
        // Expansion-ratio gate, enforced on staged counts independently of
        // archive headers. compressedBytes <= 0 means unknown: skip the ratio
        // gate but still enforce absolute quotas.
        if compressedBytes > 0 {
            let ratio = Double(totalExpanded) / Double(compressedBytes)
            guard ratio <= limits.maxExpansionRatio else {
                throw ModelError.quotaExceeded("expansion \(ratio) > \(limits.maxExpansionRatio)")
            }
        }
        try checkCancelled()

        // Byte verification: exact length + streaming hash over staged bytes.
        // Chunked here to mirror a streaming file hash; no header trust.
        var verified: [String: Data] = [:]
        for entry in manifest.entries {
            try checkCancelled()
            guard let bytes = files[entry.path] else { throw ModelError.invalid }
            guard bytes.count == entry.byteCount else { throw ModelError.invalid }
            guard bytes.count <= limits.maxAssetBytes else {
                throw ModelError.quotaExceeded("asset \(entry.path) exceeds per-asset limit")
            }
            let digest = sha256Chunked(bytes)
            guard digest == entry.sha256 else { throw ModelError.invalid }
            if entry.path.hasSuffix(".wav") || entry.role == "sample" {
                try preflightWAV(bytes, path: entry.path)
            }
            verified[entry.path] = bytes
        }
        try checkCancelled()

        // Instrument admission through the strict model decoder. Every zone
        // asset must resolve to a verified staged sample.
        var next = library
        var addedInstruments = 0
        var addedAssets = 0
        var skipped = 0
        var stagedAssetsByHash: [String: Data] = [:]
        for entry in manifest.entries where entry.role == "sample" {
            if let bytes = verified[entry.path] {
                stagedAssetsByHash[entry.sha256] = bytes
            }
        }
        for entry in manifest.entries where entry.role == "instrument" {
            try checkCancelled()
            guard let bytes = verified[entry.path] else { throw ModelError.invalid }
            let instrument = try Instrument.decodeValidated(bytes)
            // Every zone asset must be present in this package's verified set.
            for zone in instrument.zones {
                guard stagedAssetsByHash[zone.asset] != nil
                        || next.assets[zone.asset] != nil else {
                    throw ModelError.invalid
                }
            }
            if let existing = next.instruments[instrument.id] {
                let a = try existing.contentFingerprint()
                let b = try instrument.contentFingerprint()
                if a == b {
                    skipped += 1
                    continue
                }
                // Same ID, different content: refuse overwrite, keep old.
                throw ModelError.invalid
            }
            next.instruments[instrument.id] = instrument
            addedInstruments += 1
        }
        // Commit verified sample bytes deduped by hash; never overwrite with
        // different bytes under an existing hash (forgery-safe by construction
        // since the hash was just verified, but double-check on merge).
        for (hash, bytes) in stagedAssetsByHash {
            try checkCancelled()
            if let existing = next.assets[hash] {
                guard existing == bytes else { throw ModelError.invalid }
                skipped += 1
            } else {
                next.assets[hash] = bytes
                addedAssets += 1
            }
        }
        return AdmissionResult(library: next, addedInstruments: addedInstruments,
                               addedAssets: addedAssets, skippedDuplicates: skipped)
    }

    // MARK: - Path + audio preflight

    static func validateEntryPath(_ path: String) throws {
        guard !path.isEmpty, path.count <= 1024,
              !path.contains("\0"),
              !path.contains("\\"),
              !path.hasPrefix("/"),
              !path.hasPrefix("~") else { throw ModelError.invalid }
        // Drive-letter paths (C:...), URL schemes and UNC roots refused.
        if path.range(of: "^[A-Za-z]:", options: .regularExpression) != nil { throw ModelError.invalid }
        if path.contains(":") { throw ModelError.invalid }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty }) else { throw ModelError.invalid }
        for p in parts {
            guard p != ".", p != "..",
                  !p.hasPrefix("."), // no hidden/dot files in portable packs
                  p.count <= 255 else { throw ModelError.invalid }
        }
        // Canonical locations only.
        let allowedPrefixes = ["instruments/", "samples/", "patches/", "effects/", "source/", "compatibility/", "manifest.json"]
        guard allowedPrefixes.contains(where: { path == $0 || path.hasPrefix($0) }) else {
            throw ModelError.invalid
        }
    }

    /// Minimal WAV gate: RIFF/WAVE magic + plausible header length. Full
    /// decodability and frame-bound checks belong to the audio engine (F06);
    /// this only stops text/renamed bytes from passing as samples.
    static func preflightWAV(_ bytes: Data, path: String) throws {
        guard bytes.count >= 44 else { throw ModelError.invalid }
        let riff = String(bytes: bytes.prefix(4), encoding: .ascii)
        let wave = String(bytes: bytes[8..<12], encoding: .ascii)
        guard riff == "RIFF", wave == "WAVE" else { throw ModelError.invalid }
    }

    /// Chunked SHA-256 over staged bytes (64 KiB chunks) to mirror streaming
    /// file hashing without trusting archive headers.
    static func sha256Chunked(_ data: Data, chunkSize: Int = 64 * 1024) -> String {
        // Incremental length-prefix construction is unnecessary here: the
        // embedded SHA256 operates on bytes, so feed chunk digests through a
        // second pass only if needed. For prototype clarity hash directly but
        // in chunked slices to bound transient copies.
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count)
        var offset = 0
        var chunks: [[UInt8]] = []
        data.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: UInt8.self)
            while offset < base.count {
                let n = min(chunkSize, base.count - offset)
                chunks.append(Array(base[offset ..< offset + n]))
                offset += n
            }
        }
        for c in chunks { bytes.append(contentsOf: c) }
        return SHA256.hex(bytes)
    }
}
