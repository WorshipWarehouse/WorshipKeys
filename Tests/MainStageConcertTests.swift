import Foundation

@main struct MainStageConcertTests {
    @MainActor static func main()async throws {
        let fm=FileManager.default,root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let concert=root.appendingPathComponent("Generated.concert"),set="Concert.patch/Set.patch",leaf=set+"/First.patch"
        _ = try TestFixtures.exs(in:concert)
        func plist(_ object:[String:Any],_ url:URL)throws {try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true);try PropertyListSerialization.data(fromPropertyList:object,format:.binary,options:0).write(to:url)}
        func node(_ path:String,_ children:[String],_ channels:[[String:Any]])throws {
            let folder=concert.appendingPathComponent(path)
            try plist(["nodes":children,"channels":channels,"patch":["engineNode":["name":URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent]]],folder.appendingPathComponent("data.plist"))
            for channel in channels {
                var context=Data(repeating:0,count:36);context.replaceSubrange(0..<4,with:Data("OCuA".utf8))
                let isContext=channel["Channel_inputIsBus"] as? Bool==true || channel["Channel_name"] as? String=="Master"
                let bytes=isContext ? context:TestFixtures.mainStageStrip(["Fixture.exs"])
                try bytes.write(to:folder.appendingPathComponent(channel["Filename"] as! String))
            }
        }
        try plist(["Fixture":"Original concert document"],concert.appendingPathComponent("data.plist"))
        try node("Concert.patch",["Set.patch"],[["Filename":"Same.cst","Channel_name":"Persistent","UUID":"root","Channel_instID":92,"volume":1_509_949_440]])
        try node(set,["First.patch","Second.patch","Broken.patch"],[["Filename":"Aux.cst","Channel_name":"Shared reverb","Channel_inputIsBus":true],["Filename":"Master.cst","Channel_name":"Master","Channel_instID":92]])
        try node(leaf,[],[["Filename":"Same.cst","Channel_name":"Selected","UUID":"leaf","volume":535_750_245]])
        try node(set+"/Second.patch",[],[["Filename":"Same.cst","Channel_name":"Alternative","UUID":"alternative"]])
        let inventory=try MainStageConcert.inspect(concert)
        assert(inventory.entries.count==5 && Set(inventory.entries.map(\.id)).count==5)
        assert(inventory.performances.map(\.id)==[leaf,set+"/Second.patch"])
        assert(inventory.entries.last!.issue != nil,"A malformed/missing alternative stays visible without duplicating its parent")
        let destination=root.appendingPathComponent(UUID().uuidString)
        let prepared=try await MainStageConcert.prepare(inventory,source:concert,selection:leaf,to:destination)
        assert(prepared.report.channels.map(\.name)==["Persistent","Shared reverb","Master","Selected"])
        assert(prepared.report.channels[0].isMaster==false && prepared.report.channels[0].isConvertible,"Recovered instrument identity overrides an output-like numeric ID")
        assert(prepared.report.channels[1].isBus==true && prepared.report.channels[2].isMaster==true)
        assert(prepared.report.channels[3].sourceScope==leaf && prepared.report.concertSelection==leaf)
        let manifest=try JSONDecoder().decode(MainStageConcert.Manifest.self,from:Data(contentsOf:prepared.source.appendingPathComponent("concert-manifest.json")))
        assert(manifest.selection==leaf && manifest.inventory==inventory && manifest.channelOrigins.count==4)
        for (path,hash) in manifest.files {assert((try! AssetDigest.sha256(prepared.source.appendingPathComponent("Original.concert/"+path)))==hash)}
        for (derived,original) in manifest.channelOrigins {assert((try! Data(contentsOf:prepared.source.appendingPathComponent(derived)))==(try! Data(contentsOf:concert.appendingPathComponent(original))))}
        let plan=try MainStagePatch.deconstruction(prepared.report,entries:[])
        assert(plan.document.sources.map(\.role)==[.instrument,.sharedBus,.master,.instrument])
        assert(plan.document.sources[2].components!.allSatisfy{$0.scope == .master && $0.destination == .sourceArchive})
        assert(plan.document.sources[3].findings.contains("Source hierarchy: "+leaf))
        let patch=try plan.assemble();assert(patch.deconstruction!.sources.compactMap(\.destinationLayerID).count==2)
        assert(!patch.layers[0].loaded && !patch.layers[1].loaded,"Unconverted sources stay silent; contexts are not playable slots")
        let rejected=root.appendingPathComponent("Refused")
        do {_ = try await MainStageConcert.prepare(inventory,source:concert,selection:set,to:rejected);fatalError("Set node implicitly layered alternatives")}catch{}
        assert(!fm.fileExists(atPath:rejected.path))
        do {_ = try await MainStageConcert.prepare(inventory,source:concert,selection:leaf,to:destination);fatalError("Existing source archive overwritten")}catch{}
        do {_ = try await MainStageConcert.prepare(inventory,source:concert,selection:leaf,to:rejected,limits:.init(files:1,fileBytes:1,totalBytes:1));fatalError("File/copy budget ignored")}catch{}
        assert(!fm.fileExists(atPath:rejected.path))
        var cancelled=false
        do {_ = try await MainStageConcert.prepare(inventory,source:concert,selection:leaf,to:rejected,cancelled:{cancelled=true;return true});fatalError("Cancellation ignored")}catch is CancellationError {}
        assert(cancelled && !fm.fileExists(atPath:rejected.path))
        let store=PerformanceStore(),before=store.setlist.patches.count
        func wait()async throws {for _ in 0..<2000 where store.libraryImportBusy {try await Task.sleep(nanoseconds:5_000_000)};assert(!store.libraryImportBusy)}
        store.inspectMainStageConcert(concert);try await wait()
        assert(store.mainStageConcertPreview?.inventory==inventory && store.setlist.patches.count==before)
        store.prepareMainStageConcert(leaf,locations:[.init(instruments:concert,samples:concert,label:"Generated concert")]);try await wait()
        assert(store.mainStageImportReport?.concertSelection==leaf && store.librarySounds.isEmpty,"Concert selection stops for review before conversion")
        assert(store.selectedMainStageChannels==[0,3],store.libraryImportProgress ?? "No selected channels")
        let retainedDocument=root.appendingPathComponent("MainStage Sources/"+store.mainStageImportReport!.sourceArchiveID!+"/Source.patch/Original.concert/data.plist")
        let retainedBytes=try Data(contentsOf:retainedDocument);try Data("changed after review".utf8).write(to:retainedDocument)
        store.convertIncludedMainStageSounds();try await wait()
        assert(store.librarySounds.isEmpty && store.libraryImportProgress?.contains("Retained concert source changed")==true,"Tampered retained source must not publish library assets")
        try retainedBytes.write(to:retainedDocument)
        store.convertIncludedMainStageSounds();try await wait()
        assert(store.mainStageOutcomes[0].state == .converted && store.mainStageOutcomes[3].state == .converted,store.libraryImportProgress ?? "Conversion failed")
        store.previewMainStageStrips();store.assembleMainStageStrips()
        assert(store.patch.layers.prefix(2).map(\.name)==["Fixture","Fixture"] && store.patch.layers.prefix(2).allSatisfy(\.loaded))
        assert(store.patch.deconstruction?.format=="MainStage concert selection" && store.patch.deconstruction?.sources.count==4)
        assert(store.patch.deconstruction!.sources[0].findings.contains("Source hierarchy: Concert.patch"))
        let untouched=store.patch.layers[1];store.setGain(0,0.4);assert(store.patch.layers[1]==untouched)
        assert(store.saveSoundToLibrary(store.patch.layers[0],index:0));store.save()
        let saved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(saved.patches.last!.layers==store.patch.layers && saved.patches.last!.deconstruction==store.patch.deconstruction)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        for index in 0..<2 {
            store.panic();for i in 0..<2 {store.setGain(i,i==index ? 0.4:0)}
            for _ in 0..<8 {_ = try store.audio.offlineBlock()}
            store.noteOn(64,velocity:0.8)
            var energy=0.0
            for _ in 0..<24 {let buffer=try store.audio.offlineBlock();for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {let x=Double(buffer.floatChannelData![channel][frame]);assert(x.isFinite);energy+=x*x}}}
            assert(energy>0.001,"Each inherited/selected concert instrument must play independently through the actual engine")
        }
        store.panic();store.stopAudio()
        // Duplicate inherited identities cannot create two active copies.
        try node(leaf,[],[["Filename":"Same.cst","Channel_name":"Alias","UUID":"root"]])
        let aliases=try MainStageConcert.inspect(concert)
        let alias=try await MainStageConcert.prepare(aliases,source:concert,selection:leaf,to:root.appendingPathComponent(UUID().uuidString))
        assert(alias.report.channels.filter{$0.unresolvedReason != nil}.count==2 && alias.report.channels.allSatisfy{!$0.isConvertible})
        // Old previews must not capture newly edited source metadata.
        do {_ = try await MainStageConcert.prepare(inventory,source:concert,selection:leaf,to:rejected);fatalError("Changed hierarchy admitted")}catch{}
        // Depth failures propagate through parent recursion instead of being downgraded.
        let deep=root.appendingPathComponent("Deep.concert");try plist([:],deep.appendingPathComponent("data.plist"))
        var path="Concert.patch"
        for depth in 0..<34 {try plist(["nodes":depth<33 ? ["Next.patch"]:[],"channels":[[String:Any]]()],deep.appendingPathComponent(path+"/data.plist"));path+="/Next.patch"}
        do {_ = try MainStageConcert.inspect(deep);fatalError("Deep hierarchy bypassed traversal bound")}catch{}
        // Missing selected CSTs preserve declarations without blocking healthy
        // inherited/selected instruments, and never acquire invented source bytes.
        try node(leaf,[],[["Filename":"Healthy.cst","Channel_name":"Healthy selected","UUID":"healthy"],["Filename":"Absent.cst","Channel_name":"Unavailable selected","UUID":"absent","Channel_instID":92]])
        try fm.removeItem(at:concert.appendingPathComponent(leaf+"/Absent.cst"))
        let partialInventory=try MainStageConcert.inspect(concert)
        let partial=try await MainStageConcert.prepare(partialInventory,source:concert,selection:leaf,to:root.appendingPathComponent(UUID().uuidString))
        assert(partial.report.channels.count==5 && partial.report.channels[0].isConvertible && partial.report.channels[3].isConvertible)
        let unavailable=partial.report.channels[4],declaration="Original.concert/"+leaf+"/data.plist"
        assert(!unavailable.isConvertible && unavailable.isMaster==false && unavailable.sourceMetadataFile==declaration)
        assert(unavailable.unresolvedReason?.contains("Missing channel-strip source")==true)
        assert(unavailable.sha256==partial.report.preservedFiles[declaration] && partial.report.preservedFiles[unavailable.file]==nil)
        assert(!fm.fileExists(atPath:partial.source.appendingPathComponent(unavailable.file).path))
        assert(!fm.fileExists(atPath:partial.source.appendingPathComponent("Original.concert/"+leaf+"/Absent.cst").path))
        let partialPlan=try MainStagePatch.deconstruction(partial.report,entries:[]),descriptor=partialPlan.document.sources[4]
        assert(descriptor.role == .instrument && descriptor.status == .missingAssets && descriptor.file==declaration && descriptor.sha256==partial.report.preservedFiles[declaration])
        assert(descriptor.components!.contains{$0.kind == .instrument && $0.classification == .missingAssets})
        assert(descriptor.components!.contains{$0.name=="Original channel declaration" && $0.classification == .preservedExactly})
        let roundtrip=try JSONDecoder().decode(MainStagePatch.Report.self,from:JSONEncoder().encode(partial.report));assert(roundtrip==partial.report)
        assert(unavailable.unresolvedReason!.contains("Absent.cst") && !unavailable.unresolvedReason!.contains("scope-"))
        let originalDeclaration=partial.source.appendingPathComponent(declaration),declarationBytes=try Data(contentsOf:originalDeclaration)
        assert(unavailable.sha256==AssetDigest.sha256(declarationBytes))
        try Data("changed original declaration".utf8).write(to:originalDeclaration)
        do {_ = try MainStagePatch.inspect(partial.source);fatalError("Changed original declaration was accepted as missing-source evidence")}catch{}
        try declarationBytes.write(to:originalDeclaration)
        // The same bounded missing-source handling works for a standalone patch.
        let standalone=try MainStagePatch.retain(concert.appendingPathComponent(leaf),to:root.appendingPathComponent(UUID().uuidString))
        assert(standalone.channels.count==2 && standalone.channels[0].isConvertible && standalone.channels[1].sourceMetadataFile=="data.plist")
        store.inspectMainStageConcert(concert);try await wait()
        store.prepareMainStageConcert(leaf,locations:[.init(instruments:concert,samples:concert,label:"Generated partial concert")]);try await wait()
        assert(store.selectedMainStageChannels==[0,3] && store.mainStageImportReport!.channels[4].sourceMetadataFile==declaration)
        store.convertIncludedMainStageSounds();try await wait()
        assert(store.mainStageOutcomes[0].state == .converted && store.mainStageOutcomes[3].state == .converted)
        store.previewMainStageStrips();store.assembleMainStageStrips()
        assert(store.patch.layers.prefix(3).map(\.name)==["Fixture","Fixture","Absent"])
        assert(store.patch.layers[0].loaded && store.patch.layers[1].loaded && !store.patch.layers[2].loaded)
        store.save()
        let partialSaved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(partialSaved.patches.last!.layers==store.patch.layers && partialSaved.patches.last!.deconstruction==store.patch.deconstruction)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        for index in 0..<2 {
            store.panic();for i in 0..<2 {store.setGain(i,i==index ? 0.4:0)}
            for _ in 0..<8 {_ = try store.audio.offlineBlock()}
            store.noteOn(64,velocity:0.8);var energy=0.0
            for _ in 0..<24 {let buffer=try store.audio.offlineBlock();for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {let x=Double(buffer.floatChannelData![channel][frame]);assert(x.isFinite);energy+=x*x}}}
            assert(energy>0.001,"Healthy concert instruments must still render when another CST is absent")
        }
        store.panic();store.stopAudio()
        // Do not downgrade unsafe or nonregular CSTs into missing placeholders.
        let missingURL=concert.appendingPathComponent(leaf+"/Absent.cst"),outside=root.appendingPathComponent("Outside.cst")
        try TestFixtures.mainStageStrip(["Fixture.exs"]).write(to:outside)
        try fm.createSymbolicLink(at:missingURL,withDestinationURL:outside)
        do {_ = try MainStagePatch.inspect(concert.appendingPathComponent(leaf));fatalError("Unsafe CST reference became a missing placeholder")}catch{}
        try fm.removeItem(at:missingURL);try fm.removeItem(at:outside)
        try fm.createSymbolicLink(at:missingURL,withDestinationURL:outside)
        do {_ = try MainStagePatch.inspect(concert.appendingPathComponent(leaf));fatalError("Dangling CST symlink became a missing placeholder")}catch{}
        try fm.removeItem(at:missingURL);try fm.createDirectory(at:missingURL,withIntermediateDirectories:false)
        do {_ = try MainStagePatch.inspect(concert.appendingPathComponent(leaf));fatalError("Nonregular CST reference became a missing placeholder")}catch{}
        try fm.removeItem(at:missingURL)
        // Repairing the original permits a newly retained, independently verified
        // import; the old snapshot remains an accurate missing-source record.
        let repairedBytes=TestFixtures.mainStageStrip(["Fixture.exs"]);try repairedBytes.write(to:missingURL)
        let repaired=try await MainStageConcert.prepare(MainStageConcert.inspect(concert),source:concert,selection:leaf,to:root.appendingPathComponent(UUID().uuidString))
        assert(repaired.report.channels[4].sourceMetadataFile==nil && repaired.report.channels[4].isConvertible)
        assert((try! Data(contentsOf:repaired.source.appendingPathComponent(repaired.report.channels[4].file)))==repairedBytes)
        try await MainStageConcert.verifyRetained(partial.report,in:partial.source)
        // Missing inherited instrument and bus CSTs preserve their known scopes;
        // neither blocks healthy selected instruments or becomes a fake master.
        try fm.removeItem(at:concert.appendingPathComponent("Concert.patch/Same.cst"))
        try fm.removeItem(at:concert.appendingPathComponent(set+"/Aux.cst"))
        let inheritedMissing=try await MainStageConcert.prepare(MainStageConcert.inspect(concert),source:concert,selection:leaf,to:root.appendingPathComponent(UUID().uuidString))
        assert(inheritedMissing.report.channels[0].sourceMetadataFile=="Original.concert/Concert.patch/data.plist" && inheritedMissing.report.channels[1].sourceMetadataFile=="Original.concert/"+set+"/data.plist")
        assert(inheritedMissing.report.channels[3].isConvertible && inheritedMissing.report.channels[4].isConvertible)
        let inheritedPlan=try MainStagePatch.deconstruction(inheritedMissing.report,entries:[])
        assert(inheritedPlan.document.sources.map(\.role)==[.instrument,.sharedBus,.master,.instrument,.instrument])
        assert(inheritedPlan.document.sources[1].components!.allSatisfy{$0.scope == .sharedBus && $0.destination == .sourceArchive})
        let inheritedPatch=try inheritedPlan.assemble();assert(inheritedPatch.deconstruction!.sources.compactMap(\.destinationLayerID).count==3)
        setenv("STAGEKEYS_DATA_DIR", root.appendingPathComponent("automatic-concert").path, 1)
        let batch = PerformanceStore()
        let count = batch.setlist.patches.count
        batch.importSelectedSources([concert], as: .mainStage)
        for _ in 0..<2000 where batch.isImportingSources { try await Task.sleep(nanoseconds: 10_000_000) }
        let patches = Array(batch.setlist.patches.dropFirst(count))
        assert(!batch.isImportingSources && patches.count == 2, batch.libraryImportProgress ?? "Concert batch did not complete")
        assert(Set(patches.map(\.name)) == ["First · Imported", "Second · Imported"], "\(patches.map(\.name))")
        setenv("STAGEKEYS_DATA_DIR", root.path, 1)
        print("PASS concert hierarchy: explicit alternatives, inherited scopes, master/bus exclusion, unchanged original CSTs/archive hashes, malformed alternative reporting, aliases, stale preview, copy limits, cancellation, depth refusal, partial missing-CST conversion/native audio, declaration hashes, persistence, unsafe-reference refusal and repair retry")
    }
}
