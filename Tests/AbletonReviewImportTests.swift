import Foundation
import Darwin

@main struct AbletonReviewImportTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        _ = TestFixtures.sound();_ = TestFixtures.sound(1)
        let name="Generated Fixture 0.wav"
        func branch(_ name:String,_ file:String,_ low:Int,_ high:Int)->String {
            "<InstrumentBranchPreset><Name Value=\"\(name)\"/><ZoneSettings><KeyRange><Min Value=\"\(low)\"/><Max Value=\"\(high)\"/></KeyRange></ZoneSettings><DevicePresets><AbletonDevicePreset><Device><MultiSampler><Player><MultiSampleMap><SampleParts><MultiSamplePart><RootKey Value=\"60\"/><SampleRef><FileRef><Name Value=\"\(file)\"/></FileRef></SampleRef></MultiSamplePart></SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset></DevicePresets></InstrumentBranchPreset>"
        }
        let xml="<Ableton><GroupDevicePreset><Device><InstrumentGroupDevice/></Device><BranchPresets>"+branch("Lower",name,0,59)+branch("Upper",name,60,127)+branch("Missing","Missing.wav",0,127)+"</BranchPresets></GroupDevicePreset></Ableton>"
        let source=root.appendingPathComponent("Reviewed.adg"),bytes=Data(xml.utf8);try bytes.write(to:source)
        let report=try AbletonImport.inspect(bytes,name:"Reviewed")
        let samples=root.appendingPathComponent("Samples",isDirectory:true);try FileManager.default.createDirectory(at:samples,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:root.appendingPathComponent("Generated Fixture 1.wav"),to:samples.appendingPathComponent(name))
        let ambiguousLibrary=root.appendingPathComponent("Ambiguous assets")
        let ambiguous=try await AbletonImport.prepare(report,sampleRoot:root,library:ambiguousLibrary,archiveID:UUID().uuidString)
        assert(ambiguous.plan.document.sources[0].status == .unsupported && ambiguous.assets.isEmpty)
        assert(ambiguous.plan.document.sources[0].findings.contains{$0.contains("Ambiguous sample")})
        let relative=xml.replacingOccurrences(of:"<Name Value=\"\(name)\"/>",with:"<Name Value=\"\(name)\"/><RelativePath Value=\"Samples/\(name)\"/>")
        let collected=try AbletonImport.inspect(Data(relative.utf8),name:"Collected")
        let relativeLibrary=root.appendingPathComponent("Relative assets")
        let precise=try await AbletonImport.prepare(collected,sampleRoot:root,library:relativeLibrary,archiveID:UUID().uuidString)
        assert(precise.plan.document.definitions.count==2 && precise.assets.filter{$0.pathExtension=="wav"}.count==1)
        let limitLibrary=root.appendingPathComponent("Limited assets")
        let limited=try await AbletonImport.prepare(collected,sampleRoot:root,library:limitLibrary,archiveID:UUID().uuidString,limits:.init(fileBytes:1,totalBytes:1))
        assert(limited.assets.isEmpty && limited.plan.document.definitions.isEmpty)
        let totalLimited=try await AbletonImport.prepare(collected,sampleRoot:root,library:limitLibrary,archiveID:UUID().uuidString,limits:.init(fileBytes:10_000_000,totalBytes:1))
        assert(totalLimited.assets.isEmpty && totalLimited.plan.document.definitions.isEmpty)
        let unsafe=relative.replacingOccurrences(of:"Samples/\(name)",with:"../\(name)")
        let unsafePlan=try await AbletonImport.prepare(AbletonImport.inspect(Data(unsafe.utf8),name:"Unsafe"),sampleRoot:root,library:limitLibrary,archiveID:UUID().uuidString)
        assert(unsafePlan.assets.isEmpty && unsafePlan.plan.document.sources[0].status == .unsupported)
        let cancelLibrary=root.appendingPathComponent("Cancelled assets")
        var sawPartial=false
        do {
            _ = try await AbletonImport.prepare(collected,sampleRoot:root,library:cancelLibrary,archiveID:UUID().uuidString,cancelled:{
                let files=(try? FileManager.default.contentsOfDirectory(at:cancelLibrary,includingPropertiesForKeys:[.fileSizeKey])) ?? []
                if files.contains(where:{$0.pathExtension=="wav" && ((try? $0.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)>0}) {sawPartial=true;return true};return false
            })
            fatalError("Mid-copy cancellation was ignored")
        } catch is CancellationError {}
        assert(sawPartial && (try! FileManager.default.contentsOfDirectory(atPath:cancelLibrary.path)).isEmpty,"Cancellation must remove the partially written owned asset")
        // Use the narrower selected sample folder for the reviewed UI/Store flow.
        let store=PerformanceStore(),beforePatches=store.setlist.patches.count
        func wait()async throws {for _ in 0..<2000 where store.libraryImportBusy {try await Task.sleep(nanoseconds:5_000_000)};assert(!store.libraryImportBusy)}
        store.prepareAbletonSources(source,samples:samples);try await wait()
        guard let plan=store.abletonDeconstruction else{fatalError(store.libraryImportProgress ?? "No reviewed plan")}
        assert(plan.document.definitions.count==2 && store.librarySounds.filter{$0.id.hasPrefix("ableton-source-")}.count==2)
        assert(store.setlist.patches.count==beforePatches,"Preparation must not change the performance")
        let catalog=root.appendingPathComponent("sound-library.json"),catalogBytes=try Data(contentsOf:catalog)
        let managed=store.audio.externalRack!.libraryURL
        let assetsBefore=Set(try! FileManager.default.contentsOfDirectory(atPath:managed.path))
        store.prepareAbletonSources(source,samples:samples);try await wait()
        assert(store.abletonDeconstruction != nil && (try! Data(contentsOf:catalog))==catalogBytes)
        assert(Set(try! FileManager.default.contentsOfDirectory(atPath:managed.path))==assetsBefore,"Duplicate import must reuse managed instruments without copying samples or presets")
        let archive=root.appendingPathComponent("Ableton Sources/"+store.abletonDeconstruction!.document.sourceArchiveID+"/source.adg")
        try Data("tampered".utf8).write(to:archive)
        store.assembleAbletonStrips();assert(store.setlist.patches.count==beforePatches)
        try bytes.write(to:archive)
        store.assembleAbletonStrips();assert(store.setlist.patches.count==beforePatches+1)
        assert(store.patch.layers.prefix(3).map(\.name)==["Generated Fixture 0","Generated Fixture 0","Missing"])
        let saved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(saved.patches.last!.deconstruction==store.patch.deconstruction)
        store.prepareAbletonSources(source,samples:samples);try await wait()
        store.setSoundRecommended(store.librarySounds.first{$0.id.hasPrefix("ableton-source-")}!.id,true)
        let patchesBeforeStale=store.setlist.patches.count
        store.assembleAbletonStrips();assert(store.setlist.patches.count==patchesBeforeStale && store.abletonDeconstruction==nil,"Changed library metadata requires another review")
        let alternate=root.appendingPathComponent("Other.adg")
        try Data(xml.replacingOccurrences(of:"Lower",with:"Other Lower").utf8).write(to:alternate)
        let beforeFailure=try Data(contentsOf:catalog),ownedBefore=Set(try! FileManager.default.contentsOfDirectory(atPath:managed.path)),archiveRoot=root.appendingPathComponent("Ableton Sources")
        let archivesBefore=Set(try! FileManager.default.contentsOfDirectory(atPath:archiveRoot.path))
        var lock:Int32 = -1
        store.debugAbletonBeforeCommit={
            lock=open(catalog.appendingPathExtension("lock").path,O_RDWR)
            assert(lock>=0 && flock(lock,LOCK_EX|LOCK_NB)==0)
        }
        store.prepareAbletonSources(alternate,samples:samples);try await wait()
        store.debugAbletonBeforeCommit=nil;assert(flock(lock,LOCK_UN)==0);close(lock)
        assert(store.abletonDeconstruction==nil && (try! Data(contentsOf:catalog))==beforeFailure)
        assert(Set(try! FileManager.default.contentsOfDirectory(atPath:managed.path))==ownedBefore && Set(try! FileManager.default.contentsOfDirectory(atPath:archiveRoot.path))==archivesBefore,"Refused catalog commit must roll back only new assets/archive")
        store.debugAbletonBeforeCommit={store.cancelLibraryImport()}
        store.prepareAbletonSources(alternate,samples:samples);try await wait();store.debugAbletonBeforeCommit=nil
        assert((try! Data(contentsOf:catalog))==beforeFailure && Set(try! FileManager.default.contentsOfDirectory(atPath:managed.path))==ownedBefore)
        var concurrentBytes:Data?
        let editedID=store.librarySounds.first{$0.id.hasPrefix("ableton-source-")}!.id
        store.debugAbletonBeforeCommit={
            store.setSoundRecommended(editedID,false)
            concurrentBytes=try Data(contentsOf:catalog)
        }
        store.prepareAbletonSources(alternate,samples:samples);try await wait();store.debugAbletonBeforeCommit=nil
        assert(concurrentBytes != nil && (try! Data(contentsOf:catalog))==concurrentBytes!)
        assert(Set(try! FileManager.default.contentsOfDirectory(atPath:managed.path))==ownedBefore,"Concurrent catalog edits must survive while newly prepared assets roll back")
        let many=root.appendingPathComponent("Many.adg")
        let manyXML="<Ableton><GroupDevicePreset><Device><InstrumentGroupDevice/></Device><BranchPresets>"+(0..<16).map{branch("Source \($0)",name,0,127)}.joined()+"</BranchPresets></GroupDevicePreset></Ableton>"
        try Data(manyXML.utf8).write(to:many)
        store.prepareAbletonSources(many,samples:samples);try await wait()
        guard let manyPlan=store.abletonDeconstruction else{fatalError(store.libraryImportProgress ?? "Missing 16-source review")}
        let beforeLimit=store.setlist.patches.count
        store.assembleAbletonStrips();assert(store.setlist.patches.count==beforeLimit,"Sixteen sources require explicit selection")
        let selection=Set(manyPlan.document.sources.filter{$0.role == .instrument}.prefix(2).map(\.id))
        store.assembleAbletonStrips(including:selection)
        assert(store.setlist.patches.count==beforeLimit+1 && store.patch.layers.filter(\.loaded).count==2)
        assert(store.patch.deconstruction!.sources.filter{$0.role == .instrument}.count==16 && store.patch.deconstruction!.sources.compactMap(\.destinationLayerID).count==2,"Explicit omissions must retain every original source record")
        store.panic();store.stopAudio()
        print("PASS Ableton review: explicit collected paths, ambiguity/unsafe-path refusal, copy limits, partial-copy cancellation cleanup, duplicate reuse, separate review/patch commit, archive integrity, stale-review refusal and catalog-lock/cancellation rollback")
    }
}
