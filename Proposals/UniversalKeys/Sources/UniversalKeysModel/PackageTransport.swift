import Foundation

// Universal Worship Keys package transport — F06 review prototype.
// Foundation-only export/import over the F04 admission and F03 model
// contracts. This is not a ZIP reader/writer or a library store: the caller
// supplies staged file bytes keyed by package-relative paths (a ZIP
// central/local consistency check maps onto the duplicate/collision gates in
// `AssetAdmission`), and export assembles a manifest plus a compatibility
// report from a stable library revision. Real archive I/O, filesystem
// staging and durable publication map onto these checks; see
// Docs/UNIVERSAL-KEYS-PACKAGE.md.
//
// Provisional canonical encoding for the revision fingerprint: sorted-key,
// compact JSON of the ordered file table (path, byte length, SHA-256 per
// entry). The manifest itself is excluded from its own fingerprint input.
// ZIP timestamps and entry order never determine identity.

enum ExportScope: String, Codable, Equatable {
    case personal // full local fidelity, including private source bytes
    case share // distributable: private source excluded, permitted use only
}

struct ExportExclusion: Equatable {
    var instrumentID: UUID
    var name: String
    var reason: String
}

struct CompatibilityEntry: Codable, Equatable {
    var instrumentID: UUID
    var name: String
    var outcome: String // playable, approximate, captured, pluginRequired, externalMIDI, unsupported
    var missing: [String]
    var redistribution: String

    enum CodingKeys: String, CodingKey {
        case instrumentID, name, outcome, missing, redistribution
    }

    static let allowedOutcomes: Set<String> = [
        "playable", "approximate", "captured",
        "pluginRequired", "externalMIDI", "unsupported"
    ]

    init(instrumentID: UUID, name: String, outcome: String,
         missing: [String] = [], redistribution: String) {
        self.instrumentID = instrumentID; self.name = name; self.outcome = outcome
        self.missing = missing; self.redistribution = redistribution
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["instrumentID", "name", "outcome", "missing", "redistribution"],
                       context: "compatibilityEntry")
        instrumentID = try c.decode(UUID.self, forKey: .instrumentID)
        name = try c.decode(String.self, forKey: .name)
        outcome = try c.decode(String.self, forKey: .outcome)
        missing = try c.decodeIfPresent([String].self, forKey: .missing) ?? []
        redistribution = try c.decode(String.self, forKey: .redistribution)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(instrumentID, forKey: .instrumentID)
        try c.encode(name, forKey: .name)
        try c.encode(outcome, forKey: .outcome)
        try c.encode(missing, forKey: .missing)
        try c.encode(redistribution, forKey: .redistribution)
    }

    func validate() throws {
        guard Self.allowedOutcomes.contains(outcome),
              !name.isEmpty, name.count <= 200,
              ["unknown", "privateOnly", "permitted"].contains(redistribution),
              missing.count <= 64,
              missing.allSatisfy({ !$0.isEmpty && $0.count <= 500 }) else {
            throw ModelError.invalid
        }
    }
}

struct CompatibilityReport: Codable, Equatable {
    var format: String
    var version: Int
    var packageID: UUID
    var revisionFingerprint: String
    var entries: [CompatibilityEntry]
    var missingDependencies: [String]

    enum CodingKeys: String, CodingKey {
        case format, version, packageID, revisionFingerprint, entries, missingDependencies
    }

    init(format: String = "universal-keys-compatibility", version: Int = 1,
         packageID: UUID, revisionFingerprint: String,
         entries: [CompatibilityEntry] = [], missingDependencies: [String] = []) {
        self.format = format; self.version = version; self.packageID = packageID
        self.revisionFingerprint = revisionFingerprint
        self.entries = entries; self.missingDependencies = missingDependencies
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["format", "version", "packageID", "revisionFingerprint",
                                 "entries", "missingDependencies"],
                       context: "compatibilityReport")
        format = try c.decode(String.self, forKey: .format)
        version = try c.decode(Int.self, forKey: .version)
        packageID = try c.decode(UUID.self, forKey: .packageID)
        revisionFingerprint = try c.decode(String.self, forKey: .revisionFingerprint)
        entries = try c.decodeIfPresent([CompatibilityEntry].self, forKey: .entries) ?? []
        missingDependencies = try c.decodeIfPresent([String].self, forKey: .missingDependencies) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(version, forKey: .version)
        try c.encode(packageID, forKey: .packageID)
        try c.encode(revisionFingerprint, forKey: .revisionFingerprint)
        try c.encode(entries, forKey: .entries)
        try c.encode(missingDependencies, forKey: .missingDependencies)
    }

    static func decodeValidated(_ bytes: Data) throws -> CompatibilityReport {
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
        guard format == "universal-keys-compatibility", version == 1,
              requireHex64(revisionFingerprint), entries.count <= 4096,
              missingDependencies.count <= 256,
              missingDependencies.allSatisfy({ !$0.isEmpty && $0.count <= 500 }) else {
            throw ModelError.invalid
        }
        for entry in entries { try entry.validate() }
    }
}

struct ExportedPackage: Equatable {
    var manifestBytes: Data
    var files: [String: Data]
    var report: CompatibilityReport
    var excluded: [ExportExclusion]
    var fingerprint: String
}

struct ImportedPackage: Equatable {
    var result: AdmissionResult
    var report: CompatibilityReport
    var fingerprint: String
}

enum PackageTransport {
    /// Canonical revision fingerprint over the ordered file table.
    /// Excludes the manifest itself; timestamps/order never feed identity.
    static func revisionFingerprint(entries: [PackageFileEntry]) -> String {
        struct Row: Encodable {
            var path: String; var byteCount: Int; var sha256: String
        }
        let rows = entries.sorted(by: { $0.path < $1.path })
            .map { Row(path: $0.path, byteCount: $0.byteCount, sha256: $0.sha256) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Entries are validated before this runs; force-encode cannot fail.
        let bytes = (try? encoder.encode(rows)) ?? Data()
        return SHA256.hex(bytes)
    }

    /// Assembles a distributable package from a stable library revision.
    /// Export validates before publishing; diagnostics use package-relative
    /// IDs and never absolute paths. Personal scope keeps private source
    /// bytes for device transfer; share scope excludes them and admits only
    /// instruments with an explicit permitted-use record.
    static func export(library: StagedLibrary, scope: ExportScope,
                       select instruments: Set<UUID>? = nil) throws -> ExportedPackage {
        var files: [String: Data] = [:]
        var entries: [PackageFileEntry] = []
        var reportEntries: [CompatibilityEntry] = []
        var excluded: [ExportExclusion] = []
        var missing: Set<String> = []
        let packageID = UUID()

        let chosen = library.instruments.values
            .filter { instruments == nil || instruments!.contains($0.id) }
            .sorted(by: { $0.name < $1.name })
        guard !chosen.isEmpty else { throw ModelError.invalid }

        var capabilities: Set<String> = ["wav-pcm", "instrument-v1"]
        for instrument in chosen {
            if scope == .share {
                guard instrument.provenance.redistribution == "permitted",
                      !instrument.provenance.permissionNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    excluded.append(ExportExclusion(instrumentID: instrument.id, name: instrument.name,
                        reason: "Sharing requires an explicit permitted-use record; this instrument is \(instrument.provenance.redistribution). Excluded, not substituted."))
                    continue
                }
            }
            var exportable = instrument
            if scope == .share {
                // Opaque source/plugin state can embed private content, so a
                // share never carries it. The hash stays for provenance.
                exportable.provenance.sourceDocument = nil
            }
            try exportable.validate()
            let instrumentBytes = try JSONEncoder().encode(exportable)
            let instrumentHash = SHA256.hex(instrumentBytes)
            let instrumentPath = "instruments/\(exportable.id.uuidString.lowercased()).json"
            entries.append(PackageFileEntry(path: instrumentPath, byteCount: instrumentBytes.count,
                sha256: instrumentHash, mediaType: "application/json", role: "instrument"))
            files[instrumentPath] = instrumentBytes

            for asset in exportable.assets {
                // A stable revision must be complete: validate before
                // publishing rather than shipping a dangling reference.
                guard let bytes = library.assets[asset.sha256] else {
                    throw ModelError.invalid
                }
                let samplePath = "samples/\(asset.sha256).wav"
                if files[samplePath] == nil {
                    entries.append(PackageFileEntry(path: samplePath, byteCount: bytes.count,
                        sha256: asset.sha256, mediaType: "audio/wav", role: "sample"))
                    files[samplePath] = bytes
                }
            }
            if exportable.plugin != nil { capabilities.insert("plugin-descriptor-v1") }
            let outcome: String
            var needs: [String] = []
            switch exportable.representation {
            case .nativeVerified: outcome = "playable"
            case .approximation: outcome = "approximate"
            case .captured: outcome = "captured"
            case .pluginRequired:
                outcome = "pluginRequired"
                if let plugin = exportable.plugin {
                    needs.append("\(plugin.manufacturer) \(plugin.subtype) \(plugin.version)")
                }
            case .externalMIDI: outcome = "externalMIDI"
            case .unsupported: outcome = "unsupported"
            }
            for need in needs { missing.insert(need) }
            reportEntries.append(CompatibilityEntry(instrumentID: exportable.id, name: exportable.name,
                outcome: outcome, missing: needs,
                redistribution: exportable.provenance.redistribution))
        }
        guard entries.contains(where: { $0.role == "instrument" }) else {
            throw ModelError.invalid // every instrument was excluded: nothing to publish
        }
        let fingerprint = revisionFingerprint(entries: entries)
        let report = CompatibilityReport(packageID: packageID, revisionFingerprint: fingerprint,
            entries: reportEntries.sorted(by: { $0.name < $1.name }),
            missingDependencies: missing.sorted())
        try report.validate()
        let reportBytes = try JSONEncoder().encode(report)
        let reportHash = SHA256.hex(reportBytes)
        let reportPath = "compatibility/report.json"
        entries.append(PackageFileEntry(path: reportPath, byteCount: reportBytes.count,
            sha256: reportHash, mediaType: "application/json", role: "report"))
        files[reportPath] = reportBytes

        // Fingerprint travels in extensions as a JSON string fragment so
        // older readers that ignore extensions still admit the payload.
        let fingerprintJSON = String(data: try JSONEncoder().encode(fingerprint), encoding: .utf8)!
        let manifestBytes = try JSONEncoder().encode(PackageManifest(format: "universal-keys-package", version: 1,
            packageID: packageID, requiredCapabilities: capabilities.sorted(),
            entries: entries.sorted(by: { $0.path < $1.path }),
            extensions: ["revisionFingerprint": fingerprintJSON]))
        return ExportedPackage(manifestBytes: manifestBytes, files: files,
                               report: report, excluded: excluded, fingerprint: fingerprint)
    }

    /// Imports a package into a clean library at any root: paths are
    /// package-relative, so the destination root never affects identity.
    /// Verifies the revision fingerprint, then admits through `AssetAdmission`
    /// and rebuilds the compatibility report from the admitted instruments.
    static func importCleanInstall(manifestBytes: Data, files: [String: Data],
                                   compressedBytes: Int,
                                   limits: AdmissionLimits = .default,
                                   isCancelled: () -> Bool = { false }) throws -> ImportedPackage {
        let result = try AssetAdmission.admit(manifestBytes: manifestBytes, files: files,
            compressedBytes: compressedBytes, into: StagedLibrary(),
            limits: limits, isCancelled: isCancelled)
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: manifestBytes)
        guard let fingerprintJSON = manifest.extensions["revisionFingerprint"],
              let fingerprintData = fingerprintJSON.data(using: .utf8),
              let fingerprint = try? JSONDecoder().decode(String.self, from: fingerprintData),
              requireHex64(fingerprint) else {
            throw ModelError.invalid
        }
        let recomputed = revisionFingerprint(entries: manifest.entries)
        guard recomputed == fingerprint else { throw ModelError.invalid }

        // Rebuild the compatibility outcome from admitted instruments so the
        // report always describes what actually installed, and surface the
        // packaged report only as a cross-check.
        var entries: [CompatibilityEntry] = []
        var missing: Set<String> = []
        for instrument in result.library.instruments.values {
            let outcome: String
            var needs: [String] = []
            switch instrument.representation {
            case .nativeVerified: outcome = "playable"
            case .approximation: outcome = "approximate"
            case .captured: outcome = "captured"
            case .pluginRequired:
                outcome = "pluginRequired"
                if let plugin = instrument.plugin {
                    needs.append("\(plugin.manufacturer) \(plugin.subtype) \(plugin.version)")
                }
            case .externalMIDI: outcome = "externalMIDI"
            case .unsupported: outcome = "unsupported"
            }
            for need in needs { missing.insert(need) }
            entries.append(CompatibilityEntry(instrumentID: instrument.id, name: instrument.name,
                outcome: outcome, missing: needs,
                redistribution: instrument.provenance.redistribution))
        }
        if let reportBytes = files["compatibility/report.json"] {
            let packaged = try CompatibilityReport.decodeValidated(reportBytes)
            guard packaged.revisionFingerprint == fingerprint else { throw ModelError.invalid }
        }
        let report = CompatibilityReport(packageID: manifest.packageID,
            revisionFingerprint: fingerprint,
            entries: entries.sorted(by: { $0.name < $1.name }),
            missingDependencies: missing.sorted())
        try report.validate()
        return ImportedPackage(result: result, report: report, fingerprint: fingerprint)
    }
}
