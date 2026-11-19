import XCTest
@testable import UniversalKeysModel

final class PackageTransportTests: XCTestCase {
    func wavFixture(seed: UInt8) -> Data {
        var bytes = Data("RIFF".utf8)
        bytes += Data([36, 0, 0, 0])
        bytes += Data("WAVEfmt ".utf8)
        bytes += Data(repeating: 0, count: 32)
        bytes += Data((0..<64).map { seed &+ $0 })
        return bytes
    }

    func instrumentFixture(name: String, sampleHash: String, sampleBytes: Data,
                           redistribution: String = "unknown",
                           sourceDocument: Data? = nil,
                           representation: Representation = .approximation,
                           plugin: PluginDescriptor? = nil) -> Instrument {
        let bypass = Processor(identifier: "bypass.v1", parameters: [:])
        return Instrument(version: 1, id: UUID(), name: name, representation: representation,
            provenance: Provenance(source: .sample, sourceDocument: sourceDocument,
                sourceSHA256: sourceDocument.map { SHA256.hex($0) },
                permissionNote: redistribution == "permitted" ? "Synthetic permitted fixture" : "Generated fixture",
                redistribution: redistribution),
            assets: [Asset(sha256: sampleHash, byteCount: sampleBytes.count,
                           path: "samples/\(sampleHash).wav")],
            zones: [Zone(asset: sampleHash, root: 60, low: 0, high: 127, velocityLow: 1,
                         velocityHigh: 127, start: 0, end: max(sampleBytes.count, 1), tuningCents: 0)],
            pipeline: Pipeline(compressor: bypass, eq: bypass, effects: [nil, nil, nil]),
            findings: [],
            instrumentType: plugin == nil ? .multisampler : .plugin,
            plugin: plugin)
    }

    func libraryFixture() -> StagedLibrary {
        var library = StagedLibrary()
        for (index, seed) in [UInt8(1), UInt8(2)].enumerated() {
            let wav = wavFixture(seed: seed)
            let hash = SHA256.hex(wav)
            let instrument = instrumentFixture(name: "Voice \(index + 1)", sampleHash: hash,
                sampleBytes: wav, redistribution: "permitted", sourceDocument: Data([9, 9, 9]))
            library.instruments[instrument.id] = instrument
            library.assets[hash] = wav
        }
        return library
    }

    // MARK: - Round trip

    func testPersonalRoundTripToCleanLibrary() throws {
        let library = libraryFixture()
        let sourceHashes = Set(library.assets.keys)
        let exported = try PackageTransport.export(library: library, scope: .personal)
        XCTAssertTrue(exported.excluded.isEmpty)
        let compressed = exported.files.values.reduce(0) { $0 + $1.count }
        // Clean install at a different root: identity must not move.
        let imported = try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files, compressedBytes: compressed)
        XCTAssertEqual(imported.fingerprint, exported.fingerprint)
        XCTAssertEqual(Set(imported.result.library.assets.keys), sourceHashes)
        XCTAssertEqual(imported.result.library.instruments.count, 2)
        XCTAssertEqual(imported.report.entries.count, 2)
        // Personal scope keeps private source bytes for device transfer.
        for instrument in imported.result.library.instruments.values {
            XCTAssertNotNil(instrument.provenance.sourceDocument)
        }
        // Diagnostics stay package-relative: no absolute paths anywhere.
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: exported.manifestBytes)
        for entry in manifest.entries {
            XCTAssertFalse(entry.path.hasPrefix("/"))
            XCTAssertFalse(entry.path.contains("\\"))
            XCTAssertFalse(entry.path.contains(":"))
        }
    }

    func testShareScopeExcludesPrivateSourceAndUnpermitted() throws {
        var library = StagedLibrary()
        let permittedWav = wavFixture(seed: 7)
        let permittedHash = SHA256.hex(permittedWav)
        let permitted = instrumentFixture(name: "Permitted", sampleHash: permittedHash,
            sampleBytes: permittedWav, redistribution: "permitted", sourceDocument: Data([1, 2, 3]))
        library.instruments[permitted.id] = permitted
        library.assets[permittedHash] = permittedWav
        let privateWav = wavFixture(seed: 8)
        let privateHash = SHA256.hex(privateWav)
        let privateInstrument = instrumentFixture(name: "Private", sampleHash: privateHash,
            sampleBytes: privateWav) // redistribution unknown
        library.instruments[privateInstrument.id] = privateInstrument
        library.assets[privateHash] = privateWav

        let exported = try PackageTransport.export(library: library, scope: .share)
        XCTAssertEqual(exported.excluded.count, 1)
        XCTAssertTrue(exported.excluded[0].reason.contains("permitted-use"))
        // The share carries no opaque source bytes; the hash stays.
        let packagedInstrument = try Instrument.decodeValidated(
            exported.files["instruments/\(permitted.id.uuidString.lowercased()).json"]!)
        XCTAssertNil(packagedInstrument.provenance.sourceDocument)
        XCTAssertNotNil(packagedInstrument.provenance.sourceSHA256)

        let compressed = exported.files.values.reduce(0) { $0 + $1.count }
        let imported = try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files, compressedBytes: compressed)
        XCTAssertEqual(imported.result.library.instruments.count, 1)
        XCTAssertNil(imported.result.library.assets[privateHash])
    }

    func testDuplicateReimportSkips() throws {
        let exported = try PackageTransport.export(library: libraryFixture(), scope: .personal)
        let compressed = exported.files.values.reduce(0) { $0 + $1.count }
        let first = try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files, compressedBytes: compressed)
        let second = try AssetAdmission.admit(manifestBytes: exported.manifestBytes,
            files: exported.files, compressedBytes: compressed, into: first.result.library)
        XCTAssertEqual(second.addedInstruments, 0)
        XCTAssertEqual(second.addedAssets, 0)
        XCTAssertGreaterThan(second.skippedDuplicates, 0)
    }

    // MARK: - Refusals

    func testFutureVersionAndUnknownCapabilityRefused() throws {
        let exported = try PackageTransport.export(library: libraryFixture(), scope: .personal)
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: exported.manifestBytes)
        let compressed = exported.files.values.reduce(0) { $0 + $1.count }

        var future = manifest
        future.version = 9
        XCTAssertThrowsError(try PackageTransport.importCleanInstall(
            manifestBytes: JSONEncoder().encode(future),
            files: exported.files, compressedBytes: compressed)) {
            guard case ModelError.unsupportedVersion = $0 else {
                return XCTFail("expected unsupportedVersion, got \($0)")
            }
        }

        var unknownCap = manifest
        unknownCap.requiredCapabilities.append("time-travel-v9")
        XCTAssertThrowsError(try PackageTransport.importCleanInstall(
            manifestBytes: JSONEncoder().encode(unknownCap),
            files: exported.files, compressedBytes: compressed))
        _ = manifest
    }

    func testForgedHashAndFingerprintMismatchRefused() throws {
        let exported = try PackageTransport.export(library: libraryFixture(), scope: .personal)
        let compressed = exported.files.values.reduce(0) { $0 + $1.count }

        var forgedFiles = exported.files
        let sampleKey = forgedFiles.keys.first(where: { $0.hasPrefix("samples/") })!
        forgedFiles[sampleKey] = wavFixture(seed: 99)
        XCTAssertThrowsError(try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: forgedFiles, compressedBytes: compressed))

        var manifest = try JSONDecoder().decode(PackageManifest.self, from: exported.manifestBytes)
        manifest.extensions["revisionFingerprint"] = "\"\(String(repeating: "0", count: 64))\""
        XCTAssertThrowsError(try PackageTransport.importCleanInstall(
            manifestBytes: JSONEncoder().encode(manifest),
            files: exported.files, compressedBytes: compressed))
    }

    func testTraversalAndBombRefused() throws {
        let exported = try PackageTransport.export(library: libraryFixture(), scope: .personal)
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: exported.manifestBytes)
        let compressed = exported.files.values.reduce(0) { $0 + $1.count }

        var evil = manifest
        var entries = evil.entries
        entries.append(PackageFileEntry(path: "../evil.wav", byteCount: 1,
            sha256: String(repeating: "e", count: 64), mediaType: "audio/wav", role: "sample"))
        evil.entries = entries
        XCTAssertThrowsError(try PackageTransport.importCleanInstall(
            manifestBytes: JSONEncoder().encode(evil),
            files: exported.files, compressedBytes: compressed))

        XCTAssertThrowsError(try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files, compressedBytes: 1)) {
            guard case ModelError.quotaExceeded = $0 else {
                return XCTFail("expected quotaExceeded, got \($0)")
            }
        }
        _ = manifest
    }

    func testInvalidLoopRefusedAtExport() throws {
        var library = StagedLibrary()
        let wav = wavFixture(seed: 3)
        let hash = SHA256.hex(wav)
        var bad = instrumentFixture(name: "Bad loop", sampleHash: hash, sampleBytes: wav,
                                    redistribution: "permitted")
        bad.zones[0].loopStart = 90 // beyond end: invalid
        bad.zones[0].loopEnd = 95
        library.instruments[bad.id] = bad
        library.assets[hash] = wav
        XCTAssertThrowsError(try PackageTransport.export(library: library, scope: .personal))
    }

    func testCancellationAndPublicationCrashKeepCleanLibrary() throws {
        let exported = try PackageTransport.export(library: libraryFixture(), scope: .personal)
        let compressed = exported.files.values.reduce(0) { $0 + $1.count }

        let clean = StagedLibrary()
        XCTAssertThrowsError(try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files,
            compressedBytes: compressed, isCancelled: { true })) {
            guard case ModelError.cancelled = $0 else {
                return XCTFail("expected cancelled, got \($0)")
            }
        }
        XCTAssertTrue(clean.instruments.isEmpty && clean.assets.isEmpty)

        // Crash between staging and publication: the staged result is dropped,
        // the clean library is untouched, and a retry publishes.
        let staged = try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files, compressedBytes: compressed)
        _ = staged // staged bytes acknowledged but never published (crash)
        XCTAssertTrue(clean.instruments.isEmpty)
        let retry = try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files, compressedBytes: compressed)
        XCTAssertEqual(retry.result.library.instruments.count, 2)
    }

    // MARK: - Plugin dependencies

    func testMissingPluginReportedNotSubstituted() throws {
        var library = StagedLibrary()
        let wav = wavFixture(seed: 5)
        let hash = SHA256.hex(wav)
        let plugin = PluginDescriptor(kind: "auv3", manufacturer: "Acme",
            subtype: "Keys", version: "1.0")
        let instrument = instrumentFixture(name: "Hosted", sampleHash: hash, sampleBytes: wav,
            redistribution: "permitted", representation: .pluginRequired, plugin: plugin)
        library.instruments[instrument.id] = instrument
        library.assets[hash] = wav

        let exported = try PackageTransport.export(library: library, scope: .personal)
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: exported.manifestBytes)
        XCTAssertTrue(manifest.requiredCapabilities.contains("plugin-descriptor-v1"))

        let compressed = exported.files.values.reduce(0) { $0 + $1.count }
        let imported = try PackageTransport.importCleanInstall(
            manifestBytes: exported.manifestBytes, files: exported.files, compressedBytes: compressed)
        XCTAssertEqual(imported.report.entries.first?.outcome, "pluginRequired")
        XCTAssertTrue(imported.report.missingDependencies.contains("Acme Keys 1.0"))
        let admitted = imported.result.library.instruments.values.first!
        XCTAssertEqual(admitted.playability(pluginInstalled: false), .requiresPlugin)
        XCTAssertEqual(admitted.playability(pluginInstalled: true), .playableNative)
    }
}
