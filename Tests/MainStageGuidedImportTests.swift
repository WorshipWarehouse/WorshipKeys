import Foundation
import Darwin

@main struct MainStageGuidedImportTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let patch=root.appendingPathComponent("Synthetic.patch")
        let instrument=try TestFixtures.exs(in:patch)
        // Dependency preflight can read big-endian records without claiming
        // native translation support; system importer eligibility stays intact.
        var big=try Data(contentsOf:instrument);let little=try EXSNative.chunks(big)
        var offset=0
        for part in little {
            for field in [0,4,8] {big.replaceSubrange(offset+field..<offset+field+4,with:big[offset+field..<offset+field+4].reversed())}
            big.replaceSubrange(offset+16..<offset+20,with:big[offset+16..<offset+20].reversed())
            if part.kind==1 {for field in [88,92] where part.body.count>=field+4 {big.replaceSubrange(offset+84+field..<offset+84+field+4,with:big[offset+84+field..<offset+84+field+4].reversed())}}
            offset += 84+part.body.count
        }
        let bigURL=root.appendingPathComponent("Big.exs");try big.write(to:bigURL)
        let littleManifest=try EXSNative.validateSampleReferences(instrument,sampleRoot:patch)
        let bigManifest=try EXSNative.validateSampleReferences(bigURL,sampleRoot:patch)
        assert(bigManifest.sha256==littleManifest.sha256)
        do {_ = try EXSNative.chunks(big);fatalError("Big-endian native translation must remain explicitly unsupported")}catch{}
        let narrow=root.appendingPathComponent("Narrow Instruments");try FileManager.default.createDirectory(at:narrow,withIntermediateDirectories:true)
        try Data().write(to:narrow.appendingPathComponent("A.exs"));try Data().write(to:narrow.appendingPathComponent("B.exs"))
        var limitNotice:String?
        let partial=try MainStagePatch.findSamplerInstruments(["A.exs","B.exs"],in:narrow,limit:1,onLimit:{limitNotice=$0})
        assert(partial.count==1 && limitNotice?.contains("incomplete")==true)
        let sample=patch.appendingPathComponent("Fixture.wav"),sampleHash=try AssetDigest.sha256(sample),instrumentHash=try AssetDigest.sha256(instrument)
        let strip=TestFixtures.mainStageStrip(["Fixture.exs"])
        try strip.write(to:patch.appendingPathComponent("First.cst"));try strip.write(to:patch.appendingPathComponent("Second.cst"))
        try TestFixtures.mainStageStrip(["Missing.exs"]).write(to:patch.appendingPathComponent("Missing.cst"))
        let document:[String:Any]=["channels":[["Filename":"First.cst","Channel_name":"First","volume":1_509_949_440],["Filename":"Second.cst","Channel_name":"Second","volume":535_750_245],["Filename":"Missing.cst","Channel_name":"Missing"]]]
        let bytes=try PropertyListSerialization.data(fromPropertyList:document,format:.binary,options:0)
        try bytes.write(to:patch.appendingPathComponent("data.plist"))
        let reviewRoot=root.appendingPathComponent("review-data");setenv("STAGEKEYS_DATA_DIR",reviewRoot.path,1)
        let review=PerformanceStore()
        review.importMainStageAutomatically(patch,locations:[.init(instruments:patch,samples:patch,label:"Synthetic source")],convertAfterDiscovery:false)
        for _ in 0..<1500 where review.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        assert(review.librarySounds.isEmpty,"Preflight must not commit a sound before effect selection")
        let preflightStates=review.mainStageOutcomes.map(\.state)
        assert(preflightStates==[.pending,.pending,.needsSamples],"Preflight states: \(preflightStates.map(\.rawValue)); progress: \(review.libraryImportProgress ?? "nil")")
        assert(review.libraryImportProgress?.contains("No sounds were added")==true)
        review.convertIncludedMainStageSounds()
        for _ in 0..<1500 where review.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        let convertedStates=review.mainStageOutcomes.map(\.state)
        assert(convertedStates==[.converted,.converted,.needsSamples],"Conversion states: \(convertedStates.map(\.rawValue)); progress: \(review.libraryImportProgress ?? "nil")")
        let automaticRoot = root.appendingPathComponent("automatic-import")
        setenv("STAGEKEYS_DATA_DIR", automaticRoot.path, 1)
        let automatic = PerformanceStore()
        let automaticCount = automatic.setlist.patches.count
        automatic.importMainStageAutomatically(patch, locations: [.init(instruments:patch,samples:patch,label:"Synthetic source")], createPatch:true)
        for _ in 0..<1500 {
            if !automatic.libraryImportBusy && automatic.setlist.patches.count == automaticCount + 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        assert(!automatic.libraryImportBusy && automatic.setlist.patches.count == automaticCount + 1, automatic.libraryImportProgress ?? "Automatic conversion did not add a patch")
        assert(automatic.patch.layers.filter(\.loaded).count == 2)
        assert(automatic.unresolvedImportedSources.map(\.name) == ["Missing"])
        assert(automatic.message == nil)
        setenv("STAGEKEYS_DATA_DIR",root.path,1)
        let store=PerformanceStore()
        func wait()async throws{for _ in 0..<1500 where store.libraryImportBusy{try await Task.sleep(nanoseconds:10_000_000)};assert(!store.libraryImportBusy)}
        store.importMainStageAutomatically(patch,locations:[.init(instruments:patch,samples:patch,label:"Synthetic source")])
        try await wait()
        assert(store.mainStageOutcomes.map(\.state)==[.converted,.converted,.needsSamples],store.libraryImportProgress ?? "No outcomes")
        assert(store.librarySounds.filter{$0.id.hasPrefix("mainstage-channel-")}.count==2)
        assert(store.librarySounds.filter{$0.id.hasPrefix("mainstage-channel-")}.allSatisfy{$0.id.count<=256},"Converted channel IDs must fit the library schema")
        assert(store.mainStageSearches.first?.detail.contains("1 matching")==true)
        store.assembleConvertedMainStagePatch(readyOnly:true)
        assert(store.patch.layers[0].name=="Fixture" && store.patch.layers[1].name=="Fixture")
        assert(abs(store.patch.layers[1].gain-pow(10,-18.0/20))<0.00001)
        assert(store.patch.conversionNotes?.contains{$0.contains("Not included: Missing")}==true)
        store.previewMainStageStrips()
        assert(store.mainStageDeconstruction?.document.sources.count==3)
        store.assembleMainStageStrips()
        assert(store.patch.layers.prefix(3).map(\.name)==["Fixture","Fixture","Missing"])
        assert(store.unresolvedImportedSources.count==1 && store.unresolvedImportedSources[0].name=="Missing")
        assert(store.patch.layers.prefix(2).allSatisfy(\.loaded),"Missing channel must not block the two converted instruments")
        let importedSnapshot=store.patch
        let persisted=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(persisted.patches.last!.deconstruction==importedSnapshot.deconstruction)
        assert(persisted.patches.last!.layers==importedSnapshot.layers)
        assert(store.saveSoundToLibrary(store.patch.layers[0],index:0),"Imported strip must save as an independent reusable sound")
        try store.audio.prepareOffline();store.audio.configure(0,store.patch.layers[0]);store.audio.gain(0,0.3,seconds:0);store.audio.master(0.1)
        store.audio.noteOn(key:60,pitch:60,instrument:-1,layer:0,velocity:0.7)
        var energy=0.0
        for _ in 0..<40 {let buffer=try store.audio.offlineBlock();for frame in 0..<Int(buffer.frameLength){let value=Double(buffer.floatChannelData![0][frame]);assert(value.isFinite);energy+=value*value}}
        assert(energy>0.001,"Auto-discovered native EXS must play")
        store.audio.panic()
        assert(store.audio.configure(1,store.patch.layers[1]))
        store.audio.gain(0,0,seconds:0);store.audio.gain(1,0.3,seconds:0)
        store.audio.noteOn(key:64,pitch:64,instrument:-1,layer:1,velocity:0.7)
        var secondEnergy=0.0
        for _ in 0..<40 {let buffer=try store.audio.offlineBlock();for frame in 0..<Int(buffer.frameLength){let value=Double(buffer.floatChannelData![0][frame]);assert(value.isFinite);secondEnergy+=value*value}}
        assert(secondEnergy>0.001,"Second independent source must play through the real engine")
        // Integration: solo must gate the actual independently imported strips,
        // not only separately constructed sampler fixtures.
        store.start();store.master=0.2;store.reverb=0
        var firstStrip=store.patch.layers[0];firstStrip.pan = -1;store.commitLayer(0,firstStrip)
        var secondStrip=store.patch.layers[1];secondStrip.pan=1;store.commitLayer(1,secondStrip)
        store.toggleSolo(0);assert(store.isSoloed(0))
        store.setGain(1,0.8)
        func importedSoloEnergy() throws -> (Double,Double) {
            store.panic();store.noteOn(60,velocity:0.8)
            for _ in 0..<4 {_ = try store.audio.offlineBlock()} // Existing fader/mixer settling.
            var energy=[0.0,0.0]
            for _ in 0..<24 {
                let buffer=try store.audio.offlineBlock()
                for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {
                    let value=Double(buffer.floatChannelData![channel][frame]);assert(value.isFinite);energy[channel]+=value*value
                }}
            }
            store.noteOff(60);return (energy[0],energy[1])
        }
        let importedSolo=try importedSoloEnergy()
        assert(importedSolo.0>0.001 && importedSolo.1<importedSolo.0*0.0001,"Solo must isolate the imported first channel despite edits to the second")
        let firstID=store.patch.layers[0].id
        store.reorderLayer(0,1)
        assert(store.isSoloed(1) && store.patch.layers[1].id==firstID)
        assert(store.patch.deconstruction!.sources[0].destinationLayerID==firstID,"Source mappings must follow imported strip identity through solo/reorder")
        let reorderedSolo=try importedSoloEnergy()
        assert(reorderedSolo.0>0.001 && reorderedSolo.1<reorderedSolo.0*0.0001)
        assert(store.unresolvedImportedSources.count==1,"Solo/reordering must retain the visible missing instrument")
        store.save()
        let combinedSaved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(combinedSaved.patches.last!.layers==store.patch.layers && combinedSaved.patches.last!.deconstruction==store.patch.deconstruction)
        store.toggleSolo(1);assert(store.soloedLayerIDs.isEmpty)
        store.panic();store.stopAudio()
        print("PASS integration: imported independent strips retain solo, source identity, missing-source visibility, reordered rendering and saved arrangement")

        let count=store.librarySounds.count
        store.importMainStageAutomatically(patch,locations:[.init(instruments:patch,samples:patch,label:"Synthetic source")]);try await wait()
        assert(store.librarySounds.count==count && store.mainStageOutcomes[0].state == .duplicate)
        let catalog=root.appendingPathComponent("sound-library.json"),before=try Data(contentsOf:catalog)
        // A duplicate is already installed, so a failure in the rest of the batch
        // must not relabel it. Hold the catalog lock so the commit cannot finish.
        let lockPath=catalog.appendingPathExtension("lock").path,lockDescriptor=open(lockPath,O_RDWR)
        assert(lockDescriptor>=0 && flock(lockDescriptor,LOCK_EX|LOCK_NB)==0,"Could not hold the catalog lock")
        store.importMainStageAutomatically(patch,locations:[.init(instruments:patch,samples:patch,label:"Synthetic source")]);try await wait()
        flock(lockDescriptor,LOCK_UN);close(lockDescriptor)
        assert(store.mainStageOutcomes.map(\.state)==[.duplicate,.duplicate,.needsSamples],store.libraryImportProgress ?? "No outcomes")
        assert(store.mainStageOutcomes.prefix(2).allSatisfy{$0.detail.contains("Already installed")},store.mainStageOutcomes.map(\.detail).joined(separator:"; "))
        assert(store.libraryImportProgress?.contains("Another library operation")==true,store.libraryImportProgress ?? "No failure message")
        assert((try! Data(contentsOf:catalog))==before,"A refused commit must not rewrite the catalog")
        let patchesBefore=store.setlist.patches.count
        store.assembleConvertedMainStagePatch(readyOnly:true)
        assert(store.setlist.patches.count==patchesBefore+1,"Ready-only assembly must add a patch")
        assert(store.setlist.patches.last?.layers[0].name=="Fixture" && store.setlist.patches.last?.layers[1].name=="Fixture","Preserved duplicates must still assemble after a refused commit")
        assert((try! Data(contentsOf:catalog))==before,"Ready-only assembly must not publish a refused archive-ID rewrite")
        store.importMainStageAutomatically(patch,locations:[.init(instruments:patch,samples:patch,label:"Synthetic source")]);store.cancelLibraryImport();try await wait()
        assert((try! Data(contentsOf:catalog))==before)
        let other=root.appendingPathComponent("Conflicting");_ = try TestFixtures.exs(in:other)
        var conflicting=try Data(contentsOf:other.appendingPathComponent("Fixture.exs"));conflicting[20]=88;try conflicting.write(to:other.appendingPathComponent("Fixture.exs"))
        let result=MainStageDiscovery.find(["Fixture.exs"],locations:[.init(instruments:patch,samples:patch,label:"A"),.init(instruments:other,samples:other,label:"B")])
        assert(Set(result.candidates["Fixture.exs"]!.map(\.sha256)).count==2,"Different source bytes must remain ambiguous")
        let choiceRoot=root.appendingPathComponent("explicit-choice-data");setenv("STAGEKEYS_DATA_DIR",choiceRoot.path,1)
        let choiceStore=PerformanceStore()
        choiceStore.importMainStageAutomatically(patch,locations:[.init(instruments:patch,samples:patch,label:"A"),.init(instruments:other,samples:other,label:"B")],convertAfterDiscovery:false)
        for _ in 0..<1500 where choiceStore.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        assert(choiceStore.mainStageOutcomes.first?.state == .needsSamples)
        choiceStore.importMainStageSamplers(patch,allowPartial:true)
        for _ in 0..<1500 where choiceStore.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        assert(choiceStore.mainStageOutcomes.prefix(2).allSatisfy{$0.state == .converted},choiceStore.libraryImportProgress ?? "Explicit selection did not resolve ambiguity")
        setenv("STAGEKEYS_DATA_DIR",root.path,1)
        #if os(macOS)
        let standard=MainStageDiscovery.locations(source:patch,retained:patch)
        assert(standard.contains{$0.label=="User MainStage content"})
        assert(standard.contains{$0.label=="User Logic library"})
        assert(Set(standard.map{$0.instruments.standardizedFileURL.path+"\n"+$0.samples.standardizedFileURL.path}).count==standard.count)
        #endif
        let missingSamples=root.appendingPathComponent("MissingSamples")
        let orphan=try TestFixtures.exs(in:missingSamples,name:"Orphan.exs")
        try FileManager.default.removeItem(at:missingSamples.appendingPathComponent("Fixture.wav"))
        let orphanPatch=root.appendingPathComponent("Orphan.patch")
        try FileManager.default.createDirectory(at:orphanPatch,withIntermediateDirectories:true)
        try TestFixtures.mainStageStrip(["Orphan.exs"]).write(to:orphanPatch.appendingPathComponent("Orphan.cst"))
        let orphanDocument:[String:Any]=["channels":[["Filename":"Orphan.cst","Channel_name":"Orphan"]]]
        try PropertyListSerialization.data(fromPropertyList:orphanDocument,format:.binary,options:0).write(to:orphanPatch.appendingPathComponent("data.plist"))
        let orphanData=root.appendingPathComponent("orphan-data");setenv("STAGEKEYS_DATA_DIR",orphanData.path,1)
        let orphanStore=PerformanceStore()
        orphanStore.importMainStageAutomatically(orphanPatch,locations:[.init(instruments:orphan.deletingLastPathComponent(),samples:orphan.deletingLastPathComponent(),label:"Orphan source")])
        for _ in 0..<1500 where orphanStore.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        assert(orphanStore.mainStageOutcomes.first?.state == .needsSamples,orphanStore.libraryImportProgress ?? "Missing sample was not reported")
        assert(orphanStore.librarySounds.isEmpty,"An instrument with unresolved samples must not be installed")
        setenv("STAGEKEYS_DATA_DIR",root.path,1)
        let sampleAfter=try AssetDigest.sha256(sample),instrumentAfter=try AssetDigest.sha256(instrument)
        assert(sampleAfter==sampleHash && instrumentAfter==instrumentHash && (try! Data(contentsOf:patch.appendingPathComponent("data.plist")))==bytes)
        let rollbackRoot=root.appendingPathComponent("strict-data")
        setenv("STAGEKEYS_DATA_DIR",rollbackRoot.path,1)
        let strict=PerformanceStore();strict.importMainStagePatch(patch);strict.importMainStageSamplers(patch)
        for _ in 0..<1500 where strict.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        assert(strict.librarySounds.isEmpty && strict.libraryImportProgress?.contains("not committed")==true)
        for folder in ["Imported Sounds","Original Instruments"] {assert(((try? FileManager.default.contentsOfDirectory(atPath:rollbackRoot.appendingPathComponent(folder).path)) ?? []).isEmpty,"Failed batch left prepared assets")}
        strict.importMainStageSamplers(patch,allowPartial:true)
        let cancellation=Task { @MainActor in
            while strict.libraryImportBusy {
                if strict.mainStageOutcomes.contains(where:{$0.state == .prepared}) {strict.cancelLibraryImport();return}
                await Task.yield()
            }
        }
        for _ in 0..<1500 where strict.libraryImportBusy {try await Task.sleep(nanoseconds:10_000_000)}
        await cancellation.value
        assert(strict.librarySounds.isEmpty && strict.libraryImportProgress?.contains("cancelled")==true)
        for folder in ["Imported Sounds","Original Instruments"] {assert(((try? FileManager.default.contentsOfDirectory(atPath:rollbackRoot.appendingPathComponent(folder).path)) ?? []).isEmpty,"Cancelled batch left prepared assets")}
        setenv("STAGEKEYS_DATA_DIR",root.path,1)
        let modern=try TestFixtures.exs(in:root.appendingPathComponent("Modern"),name:"Modern.exs",modern:true)
        let modernStore=PerformanceStore()
        guard let modernSound=modernStore.importLibrarySound(modern,sampleRoot:modern.deletingLastPathComponent()) else{fatalError(modernStore.message ?? "Modern synthetic EXS failed")}
        assert(modernSound.nativeSampler?.conversionVersion==6)
        let restarted=PerformanceStore();assert(restarted.librarySounds.contains{$0.sound?.fileName==modernSound.fileName})
        print("Golden corpus: original generated legacy and modern EXS; MainStage installed:",FileManager.default.fileExists(atPath:"/Applications/MainStage.app"),"; conversion/playback does not launch MainStage")
        print("PASS: synthetic EXS auto-discovery/playback, partial outcomes, identical-strip channel identity, ready-only assembly, duplicate resume, cancellation, ambiguity and original hashes")
    }
}
