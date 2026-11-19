import Foundation
import AVFoundation
import Darwin

@main struct TransactionalImportTests {
    @MainActor static func main() async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        try assetAdmission(root)
        let library=SoundLibrary(url:root.appendingPathComponent("sound-library.json"))
        let a=LibrarySound(id:"first",name:"Personal Edit",collection:"My Sounds",layer:Layer(name:"Pad",instrument:1,gain:0.5))
        var b=a;b.id="second";b.name="Prepared Import"
        try library.write([a]);let original=try library.read()
        var edited=a;edited.name="Edit During Import"
        try library.write([edited]);let editedBytes=try Data(contentsOf:library.url)
        do {try library.commitImport([a,b],replacing:original);assertionFailure("Concurrent edits lost")} catch {}
        assert(try! Data(contentsOf:library.url)==editedBytes)
        do {try library.commitImport([edited,edited],replacing:[edited]);assertionFailure("Duplicate identity accepted")} catch {}
        assert(try! Data(contentsOf:library.url)==editedBytes)
        try library.commitImport([edited,b],replacing:[edited])
        assert(try! library.read()==[edited,b])
        // A separately opened descriptor models another app process holding the transaction.
        let lockURL=library.url.appendingPathExtension("lock")
        let descriptor=open(lockURL.path,O_RDWR | O_NOFOLLOW)
        assert(descriptor >= 0 && flock(descriptor,LOCK_EX | LOCK_NB)==0)
        let lockedBytes=try Data(contentsOf:library.url)
        for operation in [0,1,2] {
            do {
                switch operation {
                case 0:try library.commitImport([a],replacing:[edited,b])
                case 1:try library.write([a])
                default:_ = try library.recoverPrevious()
                }
                assertionFailure("Concurrent writer or recovery bypassed the transaction lock")
            } catch {}
            assert(try! Data(contentsOf:library.url)==lockedBytes)
        }
        assert(try! library.read()==[edited,b]) // Readers remain available.
        flock(descriptor,LOCK_UN);close(descriptor)
        try library.commitImport([edited,b],replacing:[edited,b])
        // Never follow a lock symlink, even if it points at an ordinary writable file.
        try FileManager.default.removeItem(at:lockURL)
        let target=root.appendingPathComponent("unrelated-lock-target")
        try Data("untouched".utf8).write(to:target)
        try FileManager.default.createSymbolicLink(at:lockURL,withDestinationURL:target)
        do {try library.write([a]);assertionFailure("Symlink lock accepted")} catch {}
        assert(try! Data(contentsOf:target)==Data("untouched".utf8))
        assert(try! Data(contentsOf:library.url)==lockedBytes)
        try FileManager.default.removeItem(at:lockURL)
        let before=try Data(contentsOf:library.url),store=PerformanceStore()
        let folder=root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data("unsupported EXS".utf8).write(to:folder.appendingPathComponent("Broken.exs"))
        store.importSamplerLibrary(folder);store.cancelLibraryImport()
        for _ in 0..<100 where store.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        assert(!store.libraryImportBusy && store.libraryImportProgress?.contains("cancelled")==true)
        assert(try! Data(contentsOf:library.url)==before)
        store.importSamplerLibrary(folder)
        for _ in 0..<100 where store.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        assert(!store.libraryImportBusy && store.libraryImportProgress?.contains("not committed")==true)
        assert(try! Data(contentsOf:library.url)==before)
        print("PASS: import commit preserves concurrent edits; duplicates, cancellation and invalid conversion leave catalog bytes unchanged")
    }
    static func assetAdmission(_ base: URL) throws {
        let fm=FileManager.default
        let root=base.appendingPathComponent("Immutable Assets")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let catalog=SoundLibrary(url:base.appendingPathComponent("asset-test-catalog.json"))
        let entry=LibrarySound(id:"retained",name:"Retained",collection:"My Sounds",layer:Layer(name:"Retained",instrument:1,gain:0.5))
        try catalog.write([entry])
        let catalogBytes=try Data(contentsOf:catalog.url)
        let known=base.appendingPathComponent("Known SHA-256.bin")
        try Data("abc".utf8).write(to:known)
        let knownIdentity=try AssetDigest.identity(known)
        assert(knownIdentity==AssetDigest.Identity(sha256:"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",byteCount:3))
        let raw=base.appendingPathComponent("Counted source.bin")
        let bytes=Data((0..<2_100_057).map {UInt8(truncatingIfNeeded:$0)})
        try bytes.write(to:raw)
        let identity=try AssetDigest.identity(raw)
        assert(identity.byteCount==Int64(bytes.count) && identity.sha256==AssetDigest.sha256(bytes))
        let copy=base.appendingPathComponent("Counted copy.bin")
        let copied=try AssetDigest.copyVerified(raw,to:copy,expected:identity)
        assert(copied==identity && (try! Data(contentsOf:copy))==bytes)
        assert((try! Data(contentsOf:raw))==bytes)
        let source=base.appendingPathComponent("Original audio.wav"),same=base.appendingPathComponent("Same bytes.wav")
        let audio=NordNative.wav((0..<8192).map {Int16(($0%100)*100-4000)},channels:1)
        try audio.write(to:source);try audio.write(to:same)
        let expected=try AssetDigest.identity(source)
        func prepare(_ transaction:LibraryAssetStaging,_ file:URL=source)throws->LibraryAssetStaging.Prepared {
            try LibraryAssetStaging.prepare(file,in:transaction.directory,cancellation:transaction.cancellation)
        }
        func names()throws->Set<String> {Set(try fm.contentsOfDirectory(atPath:root.path))}
        func refused(_ label:String,_ body:()throws->Void) {
            do {try body();assertionFailure("Accepted "+label)} catch {}
        }
        var transaction:LibraryAssetStaging?=try LibraryAssetStaging(root:root)
        let first=try transaction!.publish(prepare(transaction!)) {_ in}
        try transaction!.commit {try catalog.commitImport([entry],replacing:[entry])}
        transaction=nil
        assert(first.lastPathComponent==expected.sha256+".wav")
        assert((try! Data(contentsOf:first))==audio && (try! Data(contentsOf:source))==audio)
        var mode=stat();assert(lstat(first.path,&mode)==0 && mode.st_mode & S_IWUSR == 0 && mode.st_mode & (S_IRWXG|S_IRWXO) == 0)
        let retainedNames=try names()
        let retainedHash=try AssetDigest.identity(first)
        func unchanged() throws {
            let currentNames=try names();assert(currentNames==retainedNames)
            let current=try Data(contentsOf:catalog.url)
            assert(current==catalogBytes)
            let digest=try AssetDigest.identity(first)
            assert(digest==retainedHash)
        }
        // A shared object remains valid when a later catalog commit fails.
        transaction=try LibraryAssetStaging(root:root)
        let reused=try transaction!.publish(prepare(transaction!,same)) {_ in}
        assert(reused==first && transaction!.checkpoint().isEmpty)
        refused("injected disk-full catalog write") {
            try transaction!.commit {throw NSError(domain:NSPOSIXErrorDomain,code:Int(ENOSPC))}
        }
        transaction=nil;try unchanged()
        // Unsafe, absent, special and malformed inputs never publish bytes.
        let link=base.appendingPathComponent("Linked source.wav")
        try fm.createSymbolicLink(at:link,withDestinationURL:source)
        let directory=base.appendingPathComponent("Directory.wav")
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        let fifo=base.appendingPathComponent("Pipe.wav")
        assert(mkfifo(fifo.path,S_IRUSR|S_IWUSR)==0)
        let broken=base.appendingPathComponent("Broken.wav")
        try Data("not readable audio".utf8).write(to:broken)
        for file in [link,directory,fifo,broken,base.appendingPathComponent("Missing.wav")] {
            transaction=try LibraryAssetStaging(root:root)
            refused("unsafe/unreadable input") {_ = try prepare(transaction!,file)}
            transaction=nil;try unchanged()
        }
        let nonfinite=base.appendingPathComponent("Nonfinite.wav")
        let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
        let pcm=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048)!;pcm.frameLength=2048
        for frame in 0..<2048 {pcm.floatChannelData![0][frame]=frame==100 ? .nan : 0}
        do {let file=try AVAudioFile(forWriting:nonfinite,settings:format.settings);try file.write(from:pcm)}
        transaction=try LibraryAssetStaging(root:root)
        refused("non-finite audio") {_ = try prepare(transaction!,nonfinite)}
        transaction=nil;try unchanged()
        transaction=try LibraryAssetStaging(root:root)
        refused("NUL source path") {_ = try prepare(transaction!,URL(fileURLWithPath:source.path+"\0.wav"))}
        refused("NUL managed root") {_ = try LibraryAssetStaging(root:URL(fileURLWithPath:root.path+"\0"))}
        let nulCopy=base.appendingPathComponent("NUL destination")
        refused("NUL destination path") {_ = try AssetDigest.copyVerified(source,to:URL(fileURLWithPath:nulCopy.path+"\0.wav"))}
        assert(!fm.fileExists(atPath:nulCopy.path))
        transaction=nil;try unchanged()
        let percent=base.appendingPathComponent("Literal %00 audio.wav")
        try audio.write(to:percent)
        let percentIdentity=try AssetDigest.identity(percent)
        assert(percentIdentity==expected,"A literal escaped percent filename must remain supported")
        func riffChunk(_ id:String,_ payload:Data)->Data {
            var data=Data(id.utf8);let count=UInt32(payload.count)
            for shift in stride(from:0,to:32,by:8) {data.append(UInt8(truncatingIfNeeded:count >> shift))}
            data.append(payload);if payload.count%2==1 {data.append(0)}
            return data
        }
        let validContainer=riffChunk("RIFF",Data("sfbk".utf8)+riffChunk("LIST",Data("INFO".utf8))+riffChunk("LIST",Data("sdta".utf8))+riffChunk("LIST",Data("pdta".utf8)))
        let bank=base.appendingPathComponent("Container-only fixture.sf2")
        try validContainer.write(to:bank)
        transaction=try LibraryAssetStaging(root:root)
        let container=try prepare(transaction!,bank)
        assert(container.identity.byteCount==Int64(validContainer.count))
        transaction!.discard(container);transaction=nil;try unchanged()
        // Container admission is not native playability. Never pass this
        // deliberately empty structural fixture to the Apple bank loader.
        for malformed in [Data("not a sound bank".utf8),riffChunk("RIFF",Data("sfbk".utf8)),validContainer.dropLast()] {
            try Data(malformed).write(to:bank)
            transaction=try LibraryAssetStaging(root:root)
            refused("malformed RIFF sound bank") {_ = try prepare(transaction!,bank)}
            transaction=nil;try unchanged()
        }
        let rootLink=base.appendingPathComponent("Linked assets")
        try fm.createSymbolicLink(at:rootLink,withDestinationURL:root)
        refused("symlink asset root") {_ = try LibraryAssetStaging(root:rootLink)}
        // Declared length/hash do not override actual streamed bytes.
        for declaration in [AssetDigest.Identity(sha256:expected.sha256,byteCount:expected.byteCount+1),
                            AssetDigest.Identity(sha256:String(repeating:"0",count:64),byteCount:expected.byteCount)] {
            transaction=try LibraryAssetStaging(root:root)
            refused("forged asset identity") {
                _ = try LibraryAssetStaging.prepare(source,in:transaction!.directory,cancellation:transaction!.cancellation,expected:declaration)
            }
            transaction=nil;try unchanged()
        }
        let modified=base.appendingPathComponent("Modified source.bin"),modifiedCopy=base.appendingPathComponent("Modified copy.bin")
        try bytes.write(to:modified)
        var modifiedOnce=false
        refused("source changed while copying") {
            _ = try AssetDigest.copyVerified(modified,to:modifiedCopy,copied:{_ in
                if !modifiedOnce {
                    modifiedOnce=true
                    let writer=try FileHandle(forWritingTo:modified);defer{try? writer.close()}
                    try writer.write(contentsOf:Data([255]))
                }
            })
        }
        assert(!fm.fileExists(atPath:modifiedCopy.path));try unchanged()
        // A competing transaction cannot cross the same lock domain.
        transaction=try LibraryAssetStaging(root:root)
        refused("concurrent admission") {_ = try LibraryAssetStaging(root:root)}
        transaction=nil;try unchanged()
        // New bytes exercise rollback, rather than merely reusing the retained object.
        let fresh=base.appendingPathComponent("Fresh.wav")
        try NordNative.wav((0..<8192).map {Int16(($0%79)*100-3000)},channels:1).write(to:fresh)
        for boundary in 0..<4 {
            transaction=try LibraryAssetStaging(root:root)
            transaction!.debugFault={ point in
                let fail:Bool
                switch (boundary,point) {
                case (0,.verified),(1,.beforePublication),(2,.afterPublication),(3,.beforeCatalogCommit):fail=true
                default:fail=false
                }
                if fail {throw NSError(domain:NSPOSIXErrorDomain,code:Int(boundary.isMultiple(of:2) ? ENOSPC:EIO))}
            }
            refused("injected asset write/publication failure") {
                _ = try transaction!.publish(prepare(transaction!,fresh)) {_ in}
                try transaction!.commit {try catalog.commitImport([],replacing:[entry])}
            }
            transaction=nil;try unchanged()
        }
        for boundary in 0..<3 {
            transaction=try LibraryAssetStaging(root:root)
            let cancellation=transaction!.cancellation
            if boundary==0 {
                refused("cancelled streaming copy") {
                    _ = try LibraryAssetStaging.prepare(fresh,in:transaction!.directory,cancellation:cancellation,copied:{_ in cancellation.cancel()})
                }
            } else {
                transaction!.debugFault={point in
                    switch (boundary,point) {
                    case (1,.afterPublication),(2,.beforeCatalogCommit):cancellation.cancel()
                    default:break
                    }
                }
                refused("cancelled publication") {
                    _ = try transaction!.publish(prepare(transaction!,fresh)) {_ in}
                    try transaction!.commit {try catalog.commitImport([],replacing:[entry])}
                }
            }
            transaction=nil;try unchanged()
        }
        for code in [ENOSPC,EIO] {
            transaction=try LibraryAssetStaging(root:root)
            refused("injected streaming write failure") {
                _ = try LibraryAssetStaging.prepare(fresh,in:transaction!.directory,cancellation:transaction!.cancellation,
                    copied:{_ in throw NSError(domain:NSPOSIXErrorDomain,code:Int(code))})
            }
            transaction=nil;try unchanged()
        }
        // Cancellation after the worker returned a newly published receipt must
        // still record ownership before rejecting it, so no orphan is leaked.
        transaction=try LibraryAssetStaging(root:root)
        let prepared=try prepare(transaction!,fresh)
        try transaction!.willPublish(prepared)
        let publication=try LibraryAssetStaging.install(prepared,in:transaction!.root,cancellation:transaction!.cancellation)
        transaction!.cancellation.cancel()
        refused("cancellation between worker publication and adoption") {_ = try transaction!.adopt(publication)}
        transaction=nil;try unchanged()
        // A stale coordinator for this root must not adopt/delete another
        // transaction's new object, even when it receives a valid receipt.
        let oldCoordinator=try LibraryAssetStaging(root:root)
        try oldCoordinator.commit()
        transaction=try LibraryAssetStaging(root:root)
        let currentCandidate=try prepare(transaction!,fresh)
        try transaction!.willPublish(currentCandidate)
        let currentReceipt=try LibraryAssetStaging.install(currentCandidate,in:transaction!.root,cancellation:transaction!.cancellation)
        refused("receipt from a different transaction") {_ = try oldCoordinator.adopt(currentReceipt)}
        let currentFile=transaction!.root.appendingPathComponent(currentReceipt.fileName)
        let currentIdentity=try AssetDigest.identity(currentFile)
        assert(currentIdentity==currentCandidate.identity)
        _ = try transaction!.adopt(currentReceipt)
        refused("rollback current receipt") {try transaction!.commit {throw NSError(domain:NSPOSIXErrorDomain,code:Int(ENOSPC))}}
        transaction=nil;try unchanged()
        // Detect changes after publication but before the catalog commit.
        transaction=try LibraryAssetStaging(root:root)
        let candidate=try transaction!.publish(prepare(transaction!,fresh)) {_ in}
        assert(chmod(candidate.path,S_IRUSR|S_IWUSR)==0)
        try Data("changed candidate bytes".utf8).write(to:candidate)
        refused("candidate changed before commit") {try transaction!.commit {try catalog.commitImport([],replacing:[entry])}}
        transaction=nil;try unchanged()
        // A caller cannot publish an external path or a forged digest/path.
        transaction=try LibraryAssetStaging(root:root)
        refused("external candidate path") {
            _ = try transaction!.publish(.init(file:source,identity:expected,fileExtension:"wav")) {_ in assertionFailure("Validated an external candidate")}
        }
        let staged=try prepare(transaction!,fresh)
        refused("unsafe content identifier") {
            _ = try transaction!.publish(.init(file:staged.file,identity:.init(sha256:"../../outside",byteCount:0),fileExtension:"wav")) {_ in assertionFailure("Validated an unsafe identifier")}
        }
        transaction=nil;try unchanged()
        // Never replace a corrupt existing object just because its name is a hash.
        assert(chmod(first.path,S_IRUSR|S_IWUSR)==0)
        let corrupt=Data("corrupt installed object".utf8);try corrupt.write(to:first)
        transaction=try LibraryAssetStaging(root:root)
        refused("corrupt dedup target") {_ = try transaction!.publish(prepare(transaction!)) {_ in}}
        transaction=nil
        assert((try! Data(contentsOf:first))==corrupt)
        try audio.write(to:first)
        try unchanged()
        let lockFile=root.appendingPathComponent(".asset-admission.lock")
        let unrelated=base.appendingPathComponent("Unrelated lock target")
        let marker=Data("must remain untouched".utf8);try marker.write(to:unrelated)
        try fm.removeItem(at:lockFile);try fm.createSymbolicLink(at:lockFile,withDestinationURL:unrelated)
        refused("symlink admission lock") {_ = try LibraryAssetStaging(root:root)}
        assert((try! Data(contentsOf:unrelated))==marker)
        try fm.removeItem(at:lockFile);try Data().write(to:lockFile)
        try unchanged()
        print("PASS asset staging: streamed hashes/lengths, exact bytes, verified dedup, unsafe inputs, locks, cancellation and injected disk/write/publication rollback")
    }

}
