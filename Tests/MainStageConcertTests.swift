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
        assert(store.patch.layers.prefix(2).map(\.name)==["Persistent","Selected"] && store.patch.layers.prefix(2).allSatisfy(\.loaded))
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
        print("PASS concert hierarchy: explicit alternatives, inherited scopes, master/bus exclusion, unchanged original CSTs/archive hashes, malformed alternative reporting, aliases, stale preview, copy limits, cancellation and depth refusal")
    }
}
