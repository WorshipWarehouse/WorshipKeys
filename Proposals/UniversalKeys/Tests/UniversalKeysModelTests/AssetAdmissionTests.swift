import XCTest
@testable import UniversalKeysModel

final class AssetAdmissionTests: XCTestCase {
    func wavFixture() -> Data {
        var bytes = Data("RIFF".utf8)
        bytes += Data([36, 0, 0, 0])
        bytes += Data("WAVEfmt ".utf8)
        bytes += Data(repeating: 0, count: 32)
        bytes += Data(repeating: 1, count: 64)
        return bytes
    }

    func instrumentFixture(assetHash: String) -> Instrument {
        let bypass = Processor(identifier: "bypass.v1", parameters: [:])
        return Instrument(version: 1, id: UUID(), name: "Admitted", representation: .approximation,
            provenance: Provenance(source: .sample, permissionNote: "Generated fixture", redistribution: "unknown"),
            assets: [Asset(sha256: assetHash, byteCount: 0, path: "samples/\(assetHash).wav")],
            zones: [Zone(asset: assetHash, root: 60, low: 0, high: 127, velocityLow: 1, velocityHigh: 127, start: 0, end: 4, tuningCents: 0)],
            pipeline: Pipeline(compressor: bypass, eq: bypass, effects: [nil, nil, nil]), findings: [])
    }

    /// Builds a consistent staged package; hashes/lengths computed for real
    /// so tests only forge what they intend to.
    func stagedPackage(assetBytes: Data? = nil) throws -> (Data, [String: Data]) {
        let wav = assetBytes ?? wavFixture()
        let hash = SHA256.hex(wav)
        var instrument = instrumentFixture(assetHash: hash)
        instrument.assets[0].byteCount = wav.count
        let instrumentBytes = try JSONEncoder().encode(instrument)
        let instrumentHash = SHA256.hex(instrumentBytes)
        let samplePath = "samples/\(hash).wav"
        let instrumentPath = "instruments/\(instrument.id.uuidString.lowercased()).json"
        let entries = [
            PackageFileEntry(path: samplePath, byteCount: wav.count, sha256: hash, mediaType: "audio/wav", role: "sample"),
            PackageFileEntry(path: instrumentPath, byteCount: instrumentBytes.count, sha256: instrumentHash, mediaType: "application/json", role: "instrument"),
        ]
        let manifest = PackageManifest(format: "universal-keys-package", version: 1,
            packageID: UUID(), requiredCapabilities: ["wav-pcm", "instrument-v1"], entries: entries)
        let manifestBytes = try JSONEncoder().encode(manifest)
        return (manifestBytes, [samplePath: wav, instrumentPath: instrumentBytes])
    }

    func testValidAdmitAndIdempotentReimport() throws {
        let (manifestBytes, files) = try stagedPackage()
        let compressed = files.values.reduce(0) { $0 + $1.count }
        let first = try AssetAdmission.admit(manifestBytes: manifestBytes, files: files, compressedBytes: compressed)
        XCTAssertEqual(first.addedInstruments, 1)
        XCTAssertEqual(first.addedAssets, 1)
        XCTAssertEqual(first.skippedDuplicates, 0)

        let second = try AssetAdmission.admit(manifestBytes: manifestBytes, files: files,
            compressedBytes: compressed, into: first.library)
        XCTAssertEqual(second.addedInstruments, 0)
        XCTAssertEqual(second.addedAssets, 0)
        XCTAssertGreaterThanOrEqual(second.skippedDuplicates, 2)
        XCTAssertEqual(second.library, first.library)
    }

    func testForgedHashAndLengthRefusedLibraryUnchanged() throws {
        let (manifestBytes, files) = try stagedPackage()
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: manifestBytes)
        _ = manifestBytes
        let compressed = files.values.reduce(0) { $0 + $1.count }

        var forgedEntries = manifest.entries
        forgedEntries[0] = PackageFileEntry(path: forgedEntries[0].path, byteCount: forgedEntries[0].byteCount,
            sha256: String(repeating: "0", count: 64), mediaType: "audio/wav", role: "sample")
        var forged = manifest
        forged.entries = forgedEntries
        let forgedBytes = try JSONEncoder().encode(forged)
        let base = StagedLibrary()
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: forgedBytes, files: files, compressedBytes: compressed, into: base))

        var wrongLength = manifest
        var lengthEntries = manifest.entries
        lengthEntries[0] = PackageFileEntry(path: lengthEntries[0].path, byteCount: lengthEntries[0].byteCount + 1,
            sha256: lengthEntries[0].sha256, mediaType: "audio/wav", role: "sample")
        wrongLength.entries = lengthEntries
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(wrongLength),
            files: files, compressedBytes: compressed, into: base))
    }

    func testMissingAssetReferenceRefused() throws {
        let wav = wavFixture()
        let hash = SHA256.hex(wav)
        var instrument = instrumentFixture(assetHash: hash)
        instrument.assets[0].byteCount = wav.count
        // Zone points at an asset the package never stages.
        instrument.zones[0].asset = String(repeating: "c", count: 64)
        let instrumentBytes = try JSONEncoder().encode(instrument)
        let instrumentHash = SHA256.hex(instrumentBytes)
        let samplePath = "samples/\(hash).wav"
        let instrumentPath = "instruments/\(instrument.id.uuidString.lowercased()).json"
        let manifest = PackageManifest(format: "universal-keys-package", version: 1, packageID: UUID(),
            entries: [
                PackageFileEntry(path: samplePath, byteCount: wav.count, sha256: hash, mediaType: "audio/wav", role: "sample"),
                PackageFileEntry(path: instrumentPath, byteCount: instrumentBytes.count, sha256: instrumentHash, mediaType: "application/json", role: "instrument"),
            ])
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(manifest),
            files: [samplePath: wav, instrumentPath: instrumentBytes], compressedBytes: wav.count + instrumentBytes.count))
    }

    func testTraversalDuplicateAndCollisionRefused() throws {
        let (manifestBytes, files) = try stagedPackage()
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: manifestBytes)
        let compressed = files.values.reduce(0) { $0 + $1.count }

        for bad in ["../evil.wav", "/abs.wav", #"C:\x.wav"#, "samples/../evil.wav", "samples/./x.wav", "samples/.hidden.wav", "other/x.wav"] {
            var m = manifest
            var entries = m.entries
            entries.append(PackageFileEntry(path: bad, byteCount: 1, sha256: String(repeating: "d", count: 64), mediaType: "audio/wav", role: "sample"))
            m.entries = entries
            XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(m), files: files, compressedBytes: compressed), "path \(bad) must be refused")
        }

        var dup = manifest
        dup.entries.append(dup.entries[0])
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(dup), files: files, compressedBytes: compressed))

        // Case-folding collision: same path in different case.
        var colliding = manifest
        var centries = colliding.entries
        let upper = centries[0].path.uppercased()
        XCTAssertNotEqual(upper, centries[0].path)
        centries.append(PackageFileEntry(path: upper, byteCount: centries[0].byteCount, sha256: centries[0].sha256, mediaType: "audio/wav", role: "sample"))
        colliding.entries = centries
        var extendedFiles = files
        extendedFiles[upper] = files[centries[0].path]
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(colliding), files: extendedFiles, compressedBytes: compressed))
        _ = manifestBytes
    }

    func testFutureVersionAndUnknownCapabilityRefused() throws {
        let (manifestBytes, files) = try stagedPackage()
        let manifest = try JSONDecoder().decode(PackageManifest.self, from: manifestBytes)
        let compressed = files.values.reduce(0) { $0 + $1.count }

        var future = manifest
        future.version = 2
        // Header gate fires before payload decode.
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(future), files: files, compressedBytes: compressed)) {
            guard case ModelError.unsupportedVersion = $0 else { return XCTFail("expected unsupportedVersion, got \($0)") }
        }

        var unknownCap = manifest
        unknownCap.requiredCapabilities = ["time-travel-v9"]
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(unknownCap), files: files, compressedBytes: compressed))
        _ = manifest
    }

    func testQuotasAndExpansionBombRefused() throws {
        let (manifestBytes, files) = try stagedPackage()
        let total = files.values.reduce(0) { $0 + $1.count }

        // Absurd expansion ratio: claim the archive was 1 byte.
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: manifestBytes, files: files, compressedBytes: 1)) {
            guard case ModelError.quotaExceeded = $0 else { return XCTFail("expected quotaExceeded, got \($0)") }
        }

        var tiny = AdmissionLimits.default
        tiny.maxJSONBytes = 8
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: manifestBytes, files: files, compressedBytes: total, limits: tiny)) {
            guard case ModelError.quotaExceeded = $0 else { return XCTFail("expected quotaExceeded, got \($0)") }
        }

        var entryCap = AdmissionLimits.default
        entryCap.maxEntries = 1
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: manifestBytes, files: files, compressedBytes: total, limits: entryCap)) {
            guard case ModelError.quotaExceeded = $0 else { return XCTFail("expected quotaExceeded, got \($0)") }
        }
        _ = total
    }

    func testCancellationLeavesLibraryUnchanged() throws {
        let (manifestBytes, files) = try stagedPackage()
        let compressed = files.values.reduce(0) { $0 + $1.count }
        let base = StagedLibrary()
        var calls = 0
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: manifestBytes, files: files,
            compressedBytes: compressed, into: base, isCancelled: { calls += 1; return true })) {
            guard case ModelError.cancelled = $0 else { return XCTFail("expected cancelled, got \($0)") }
        }
        XCTAssertEqual(base.instruments.count, 0)
        XCTAssertEqual(base.assets.count, 0)
    }

    func testNonWAVBytesRefusedAsSample() throws {
        let text = Data("not audio at all, just text bytes....................".utf8)
        // Pad to the 44-byte minimum so the failure is the magic check, not length.
        var padded = text
        while padded.count < 48 { padded += Data([0]) }
        // The package builder does not validate audio; admission must refuse.
        let hash = SHA256.hex(padded)
        var instrument = instrumentFixture(assetHash: hash)
        instrument.assets[0].byteCount = padded.count
        let instrumentBytes = try JSONEncoder().encode(instrument)
        let samplePath = "samples/\(hash).wav"
        let instrumentPath = "instruments/\(instrument.id.uuidString.lowercased()).json"
        let manifest = PackageManifest(format: "universal-keys-package", version: 1, packageID: UUID(),
            entries: [
                PackageFileEntry(path: samplePath, byteCount: padded.count, sha256: hash, mediaType: "audio/wav", role: "sample"),
                PackageFileEntry(path: instrumentPath, byteCount: instrumentBytes.count, sha256: SHA256.hex(instrumentBytes), mediaType: "application/json", role: "instrument"),
            ])
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(manifest),
            files: [samplePath: padded, instrumentPath: instrumentBytes],
            compressedBytes: padded.count + instrumentBytes.count))
    }

    func testSameIDConflictRefusesOverwrite() throws {
        let (manifestBytes, files) = try stagedPackage()
        let compressed = files.values.reduce(0) { $0 + $1.count }
        let first = try AssetAdmission.admit(manifestBytes: manifestBytes, files: files, compressedBytes: compressed)

        // Rebuild the same package ID path but with a different instrument ID
        // colliding on purpose: take the admitted instrument, mutate it, keep its UUID.
        let existingID = first.library.instruments.keys.first!
        var existing = first.library.instruments[existingID]!
        existing.name = "Mutated content under the same identity"
        let wav = wavFixture()
        let bytes = try JSONEncoder().encode(existing)
        let samplePath = "samples/\(SHA256.hex(wav)).wav"
        let instrumentPath = "instruments/\(existingID.uuidString.lowercased()).json"
        let manifest = PackageManifest(format: "universal-keys-package", version: 1, packageID: UUID(),
            entries: [
                PackageFileEntry(path: samplePath, byteCount: wav.count, sha256: SHA256.hex(wav), mediaType: "audio/wav", role: "sample"),
                PackageFileEntry(path: instrumentPath, byteCount: bytes.count, sha256: SHA256.hex(bytes), mediaType: "application/json", role: "instrument"),
            ])
        XCTAssertThrowsError(try AssetAdmission.admit(manifestBytes: JSONEncoder().encode(manifest),
            files: [samplePath: wav, instrumentPath: bytes],
            compressedBytes: wav.count + bytes.count, into: first.library))
        // Original survives.
        XCTAssertEqual(first.library.instruments[existingID]?.name, "Admitted")
    }
}
