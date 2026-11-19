import Foundation
import Darwin
import Combine

/// Selection, identity and summary rules for multi-file library import (#8).
/// Planning checks plus generated-audio Store transactions, rollback and restart.
struct LongImportFailure: LocalizedError {
    var errorDescription: String? { String(repeating: "y", count: 400) }
}

@main struct LibraryBulkImportTests {
    @MainActor static func main() async throws {
        let base = URL(fileURLWithPath: "/tmp/stagekeys-bulk")
        let alpha = base.appendingPathComponent("Alpha.wav")
        let beta = base.appendingPathComponent("Beta.aif")

        // A repeated selection is prepared once, in a deterministic order that
        // does not follow the picker's own ordering.
        assert(LibraryBulkImport.uniqueSources([beta, alpha, beta]).map(\.lastPathComponent) == ["Alpha.wav", "Beta.aif"])
        assert(LibraryBulkImport.uniqueSources([alpha, base.appendingPathComponent("sub/../Alpha.wav")]).count == 1)
        assert(LibraryBulkImport.uniqueSources([]).isEmpty)

        // Only sampler instruments need the extra folder prompt, so the picker
        // refuses to import several of those in one batch.
        assert(LibraryBulkImport.needsSampleFolder(base.appendingPathComponent("Piano.EXS")))
        assert(LibraryBulkImport.needsSampleFolder(base.appendingPathComponent("Kit.aupreset")))
        assert(LibraryBulkImport.needsSampleFolder(base.appendingPathComponent("Odd.xyz")))
        assert(!LibraryBulkImport.needsSampleFolder(base.appendingPathComponent("Pad.wav")))
        assert(!LibraryBulkImport.needsSampleFolder(base.appendingPathComponent("Bank.SF2")))
        assert(!LibraryBulkImport.needsSampleFolder(base.appendingPathComponent("Take.AIFF")))

        // Content identity covers both a managed copy and a retained original.
        let managedDigest = String(repeating: "a", count: 64)
        let retainedDigest = String(repeating: "b", count: 64)
        var managed = LibrarySound(id: "managed", name: "Managed Pad", collection: "My Sounds",
                                   layer: Layer(name: "Pad", instrument: 1, gain: 0.5))
        managed.managedFileSHA256 = managedDigest
        var retained = LibrarySound(id: "retained", name: "Retained Piano", collection: "My Sounds",
                                    layer: Layer(name: "Piano", instrument: 2, gain: 0.5))
        retained.originalInstrument = StageKeysSampler.Original(
            file: "Original Instruments/" + retainedDigest + ".exs", sha256: retainedDigest)
        let existing = [managed, retained]
        assert(LibraryBulkImport.duplicateName(digest: managedDigest, in: existing) == "Managed Pad")
        assert(LibraryBulkImport.duplicateName(digest: retainedDigest, in: existing) == "Retained Piano")
        assert(LibraryBulkImport.duplicateName(digest: String(repeating: "c", count: 64), in: existing) == nil)
        // A digest that is not a SHA-256 hex string can never claim a match.
        assert(LibraryBulkImport.duplicateName(digest: "abc", in: existing) == nil)

        // The summary counts a mixed batch and names the first failures only.
        let mixed: [LibraryBulkImport.Outcome] = [
            .added(name: "Felt Piano"),
            .added(name: "Strings"),
            .skipped(name: "Felt Piano", reason: "Already in My Sounds"),
            .failed(name: "Broken.exs", reason: "The instrument could not be read.")
        ]
        let summary = LibraryBulkImport.summary(mixed)
        assert(summary == "Added 2 sounds to My Sounds. Skipped 1 already installed or selected twice. 1 failed: Broken.exs (The instrument could not be read.)", summary)
        assert(LibraryBulkImport.summary([.added(name: "Felt Piano")]) == "Added Felt Piano to My Sounds.")
        assert(LibraryBulkImport.summary([.skipped(name: "Pad.wav", reason: "Repeated selection")]) == "Skipped 1 already installed or selected twice.")
        assert(LibraryBulkImport.summary([]) == "No sounds were added.")
        let manyFailures = (0..<5).map { LibraryBulkImport.Outcome.failed(name: "File \($0)", reason: "Rejected") }
        let many = LibraryBulkImport.summary(manyFailures)
        assert(many == "5 failed: File 0 (Rejected); File 1 (Rejected); File 2 (Rejected); …", many)

        // Failure text shown beside a file stays bounded.
        assert(LibraryBulkImport.failureReason(LongImportFailure()).count == 200)
        assert(LibraryBulkImport.failureReason(CocoaError(.fileReadNoSuchFile)) == CocoaError(.fileReadNoSuchFile).localizedDescription)
        assert(LibraryBulkImport.displayName(base.appendingPathComponent(String(repeating: "n", count: 120) + ".wav")).count == 80)

        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let a=root.appendingPathComponent("A.wav"),duplicate=root.appendingPathComponent("A Copy.wav"),b=root.appendingPathComponent("B.wav"),c=root.appendingPathComponent("C.wav")
        func wave(_ seed:Int)->Data {NordNative.wav((0..<2048).map{Int16(($0%seed)*100-2000)},channels:1)}
        try wave(40).write(to:a);try wave(40).write(to:duplicate);try wave(30).write(to:b);try wave(20).write(to:c)
        let store=PerformanceStore();store.save()
        let session=try Data(contentsOf:root.appendingPathComponent("setlist.json"))
        func wait()async throws {for _ in 0..<2000 where store.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)};assert(!store.libraryImportBusy)}
        store.importLibrarySounds([a,duplicate,b]);try await wait()
        assert(store.librarySounds.count==2,store.libraryImportProgress ?? "")
        assert(store.libraryImportProgress?.contains("Skipped 1")==true)
        let catalog=root.appendingPathComponent("sound-library.json"),saved=try Data(contentsOf:catalog)
        let managedDirectory=store.audio.externalRack!.libraryURL
        let files=Set(try FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))
        store.importLibrarySounds([a,b]);try await wait()
        assert((try! Data(contentsOf:catalog))==saved && Set(try! FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))==files)
        let descriptor=open(catalog.appendingPathExtension("lock").path,O_RDWR)
        assert(descriptor>=0 && flock(descriptor,LOCK_EX|LOCK_NB)==0)
        store.importLibrarySounds([c]);try await wait()
        flock(descriptor,LOCK_UN);close(descriptor)
        assert(store.libraryImportProgress?.contains("not committed")==true)
        assert((try! Data(contentsOf:catalog))==saved && Set(try! FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))==files,"Refused commit must roll back unique batch assets")
        // The observable prepared phase occurs after the final source was copied.
        // Cancel there to exercise rollback of already-prepared assets.
        let observation=store.$libraryImportProgress.sink {progress in
            if progress?.hasPrefix("Prepared ")==true {store.cancelLibraryImport()}
        }
        store.importLibrarySounds([c]);try await wait();observation.cancel()
        assert(store.libraryImportProgress?.contains("cancelled")==true)
        assert((try! Data(contentsOf:catalog))==saved && Set(try! FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))==files)
        store.importLibrarySounds([c]);try await wait();assert(store.librarySounds.count==3,"A cancelled source must be retryable")
        assert((try! Data(contentsOf:root.appendingPathComponent("setlist.json")))==session,"Batch import must not edit the active session")
        let invalidName=root.appendingPathComponent(String(repeating:"A",count:210)+".wav")
        let retry=root.appendingPathComponent("Valid retry.wav")
        try wave(13).write(to:invalidName);try wave(13).write(to:retry)
        let assetsBeforeMixed=Set(try FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))
        store.importLibrarySounds([invalidName,retry]);try await wait()
        assert(store.librarySounds.count==4 && store.libraryImportProgress?.contains("1 failed")==true,store.libraryImportProgress ?? "")
        let assetsAfterMixed=Set(try FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))
        assert(assetsAfterMixed.subtracting(assetsBeforeMixed).count==1,"Invalid per-file admission must not leave a managed asset")
        let restart=PerformanceStore();assert(restart.librarySounds.count==4)
        assert((try! Data(contentsOf:a))==wave(40))
        let unchangedCatalog=try Data(contentsOf:catalog)
        let unchangedAssets=Set(try FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))
        let d=root.appendingPathComponent("D new.wav"),e=root.appendingPathComponent("E new.wav")
        try wave(17).write(to:d);try wave(19).write(to:e)
        // A failure after another file was admitted must abort the transaction,
        // not downgrade an infrastructure failure to a per-file skipped result.
        var publicationCount=0
        store.debugAssetImportFault={ boundary in
            if case .afterPublication=boundary {
                publicationCount += 1
                if publicationCount==2 {throw NSError(domain:NSPOSIXErrorDomain,code:Int(ENOSPC))}
            }
        }
        store.importLibrarySounds([d,e]);try await wait()
        store.debugAssetImportFault=nil
        assert(publicationCount==2)
        assert((try! Data(contentsOf:catalog))==unchangedCatalog,
               "Disk-full after an admitted file must preserve the entire current catalog")
        assert(Set(try! FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))==unchangedAssets)
        assert(store.librarySounds.count==4 && store.libraryImportProgress?.contains("not committed")==true)
        // Source/catalog identity alone cannot prove a healthy installed copy.
        let digest=AssetDigest.sha256(wave(40))
        let installed=store.librarySounds.first { $0.managedFileSHA256==digest }!
        let installedFile=managedDirectory.appendingPathComponent(installed.sound!.fileName!)
        assert(chmod(installedFile.path,S_IRUSR|S_IWUSR)==0)
        let corrupt=Data("corrupt managed bytes".utf8);try corrupt.write(to:installedFile)
        store.importLibrarySounds([a]);try await wait()
        assert(store.libraryImportProgress?.contains("failed")==true && store.libraryImportProgress?.contains("Skipped")==false)
        assert((try! Data(contentsOf:catalog))==unchangedCatalog && (try! Data(contentsOf:installedFile))==corrupt)
        try wave(40).write(to:installedFile);assert(chmod(installedFile.path,S_IRUSR)==0)
        // The synchronous single-file adapter owns the same rollback boundary,
        // including a reused object that must survive a refused catalog write.
        store.debugAssetImportFault={boundary in
            if case .beforeCatalogCommit=boundary {throw NSError(domain:NSPOSIXErrorDomain,code:Int(ENOSPC))}
        }
        assert(store.importLibrarySound(a)==nil)
        assert(store.importLibrarySound(d)==nil)
        store.debugAssetImportFault=nil
        assert((try! Data(contentsOf:catalog))==unchangedCatalog)
        assert(Set(try! FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))==unchangedAssets)
        assert((try! Data(contentsOf:installedFile))==wave(40))
        let invalidBank=root.appendingPathComponent("Invalid.sf2")
        try Data("not a sound bank".utf8).write(to:invalidBank)
        assert(store.importLibrarySound(invalidBank)==nil)
        assert((try! Data(contentsOf:catalog))==unchangedCatalog)
        assert(Set(try! FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))==unchangedAssets)
        let shared=store.importLibrarySound(a)
        assert(shared?.fileName==installed.sound!.fileName && store.librarySounds.count==5,
               "A separately named catalog entry can reuse verified immutable bytes")
        assert(Set(try! FileManager.default.contentsOfDirectory(atPath:managedDirectory.path))==unchangedAssets)
        assert((try! Data(contentsOf:root.appendingPathComponent("setlist.json")))==session)
        print("PASS: bulk import selection order, sampler-instrument boundary, duplicate identity, bounded summary and failure text")
    }
}
