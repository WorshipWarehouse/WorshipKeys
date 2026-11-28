import Foundation

@main struct ReviewedNordSharedGraphTests {
    @MainActor static func main()throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        var raw=Data("CBIN".utf8);raw.append(Data(repeating:0,count:60))
        let common:[String:Any]=["enabled":true,"enabledSceneII":true,"octaveShift":0,"sustainPedal":true,"kbZones":"1111"]
        var organA=common;organA["kind"]="organ";organA["id"]="A";organA["volume"]=["value":"-6.0 dB"]
        var organB=organA;organB["id"]="B";organB["volume"]=["value":"-12.0 dB"]
        var piano=common;piano["kind"]="piano";piano["id"]="A";piano["volume"]=["value":"-3.0 dB"];piano["pianoModelId"]=123;piano["pianoModelName"]="Generated piano dependency";piano["ampSimEq"]=["on":true,"mode":"TO ROTARY"]
        var unresolved=common;unresolved["kind"]="synth";unresolved["id"]="A";unresolved["volume"]=["value":"0.0 dB"];unresolved["source"]="synthesis"
        let trem:[String:Any]=["on":true,"mode":"TREM","rate":["value":"2.0 Hz"],"amount":["value":"7.0"],"masterClock":false]
        let rotor:[String:Any]=["on":false,"stop":false,"fast":true,"drive":"2.9"]
        let effects:[String:Any]=["mod1":trem,"comp":["on":true,"amount":"5.0","response":"fast"],"rotary":rotor]
        let envelope:[String:Any]=["schema":NordProgram.schema,"model":"ns4","decoder":["repository":"WorshipWarehouse/opennord","revision":String(repeating:"a",count:40),"license":"AGPL-3.0-or-later"],"source":["bytes":raw.base64EncodedString(),"sha256":AssetDigest.sha256(raw),"fileName":"Generated shared program.ns4p"],"program":["parsed":true,"kind":"program","name":"Generated shared setup","activeScene":"I","layers":[organA,organB,piano,unresolved],"organFx":effects,"warnings":[String]()],"parameters":[]]
        let bytes=try JSONSerialization.data(withJSONObject:envelope,options:[.sortedKeys]),file=root.appendingPathComponent("Generated.uwknord")
        let store=PerformanceStore();store.setlist=TestFixtures.setlist()
        store.librarySounds=(0..<2).map{index in let layer=TestFixtures.layer(index);return LibrarySound(id:"generated-native-\(index)",name:layer.name,collection:"Generated",sound:layer.external,layer:layer)}
        try bytes.write(to:file);store.inspectNordProgram(file)
        let ids=store.nordProgramPreview!.plan.document.sources.filter{$0.role == .instrument}.map(\.id)
        for i in 0..<3 {store.setNordProgramReplacement(ids[i],store.librarySounds[i==2 ? 1:0].id)}
        let original=store.nordProgramPreview!.plan,chain=original.document.sources.first{$0.name=="Organ shared effects"}!,rotary=original.document.sources.first{$0.name=="Shared rotary"}!
        let tremID=chain.components!.first{$0.name=="mod1"}!.id,rotorID=rotary.components!.first{$0.effect != nil}!.id
        let compID=chain.components!.first{$0.name=="comp"}!.id
        let components=[chain.id:Set([tremID]),rotary.id:Set([rotorID])]
        let inputs:[PerformanceDeconstruction.SharedGraphBinding.Input]=[.init(sourceID:ids[0],busID:chain.id,level:1),.init(sourceID:ids[1],busID:chain.id,level:0.5),.init(sourceID:ids[2],busID:rotary.id,level:0.8)]
        func rejected(_ body:()throws->Void) {do {try body();assertionFailure("Invalid graph review accepted")}catch{}}
        rejected{_ = try original.reviewingSharedGraph(components:components,inputs:inputs,acknowledgedApproximation:false)}
        rejected{_ = try original.reviewingSharedGraph(components:[chain.id:Set([compID])],inputs:inputs,acknowledgedApproximation:true)}
        rejected{_ = try original.reviewingSharedGraph(components:components,inputs:[.init(sourceID:ids[0],busID:rotary.id,level:1)],acknowledgedApproximation:true)}
        rejected{_ = try original.reviewingSharedGraph(components:components,inputs:[.init(sourceID:ids[3],busID:chain.id,level:1)],acknowledgedApproximation:true)}
        store.reviewImportedSharedGraph(source:.nord,components:components,inputs:inputs,acknowledged:true)
        let reviewed=store.nordProgramPreview!.plan
        assert(reviewed.document.version==5 && reviewed.document.valid && reviewed.document.sources==original.document.sources)
        assert(reviewed.document.reviewedSharedGraph?.stages.count==2 && reviewed.preparedLayers[ids[0]]!.audioRouting.mainOutput==false)
        let removed=try reviewed.removingSharedGraphReview();assert(removed.document==original.document && removed.preparedLayers==original.preparedLayers)
        var edited=reviewed;edited.preparedLayers[ids[0]]!.channelSettings.audioRouting!.mainOutput=true
        rejected{_ = try edited.removingSharedGraphReview()};rejected{_ = try edited.assemble()}
        var invalid=reviewed.document;invalid.reviewedSharedGraph!.stages[0].componentIDs=[compID];assert(!invalid.valid)
        invalid=reviewed.document;invalid.reviewedSharedGraph!.acknowledgedApproximation=false;assert(!invalid.valid)
        invalid=reviewed.document;invalid.reviewedSharedGraph!.inputs.append(inputs[0]);assert(!invalid.valid)
        invalid=reviewed.document;invalid.reviewedSharedGraph!.stages[1].stageID=invalid.reviewedSharedGraph!.stages[0].stageID;assert(!invalid.valid)
        rejected{_ = try reviewed.reviewingSharedHall(sourceBusID:chain.id,sends:[ids[0]:1],acknowledgedApproximation:true)}
        let subset=try reviewed.assemble(including:[ids[0],ids[3]])
        assert(subset.layers[0].loaded && !subset.layers[1].loaded && subset.sharedProcessingGraph!.stages.flatMap(\.inputs).count==1)
        assert(subset.deconstruction!.reviewedSharedGraph!.inputs.count==3,"Omitted source input provenance is retained without a fallback voice")
        let replacements=store.nordProgramReplacements;store.setNordProgramReplacement(ids[0],nil);assert(store.nordProgramReplacements==replacements)
        let count=store.setlist.patches.count,entry=store.librarySounds[0]
        store.librarySounds[0].sound!.name="Changed authorized replacement"
        store.assembleNordProgram();assert(store.setlist.patches.count==count && store.nordProgramPreview?.plan.document.reviewedSharedGraph==nil,"A changed library must require review before activation")
        store.librarySounds[0]=entry;store.setNordProgramReplacement(ids[0],entry.id)
        store.reviewImportedSharedGraph(source:.nord,components:components,inputs:inputs,acknowledged:true)
        store.assembleNordProgram();assert(store.setlist.patches.count==count+1,store.message ?? "No assembled shared patch")
        let patch=store.patch,report=patch.deconstruction!,graph=patch.sharedProcessingGraph!
        assert(patch.layers.prefix(3).allSatisfy(\.loaded) && !patch.layers[3].loaded && graph.stages.count==2 && graph.connections.count==1)
        assert(patch.layers.prefix(3).allSatisfy{$0.effects.allSatisfy{$0.kind==0}},"Shared processors must not be duplicated onto source strips")
        assert(report.sources==store.patch.deconstruction!.sources && report.sources.first{$0.id==chain.id}!.components==chain.components)
        let nativeChain=report.reviewedSharedGraph!.stages.first{$0.sourceID==chain.id}!.stageID,nativeRotary=report.reviewedSharedGraph!.stages.first{$0.sourceID==rotary.id}!.stageID
        assert(graph.connections[0].fromStageID==nativeChain && graph.connections[0].toStageID==nativeRotary)
        assert(graph.stages.first{$0.id==nativeChain}!.mainOutput==false && graph.stages.first{$0.id==nativeRotary}!.inputs.contains{$0.layerID==patch.layers[2].id})
        assert(graph.stages.first{$0.id==nativeChain}!.rack.effects==[chain.components!.first{$0.id==tremID}!.effect!])
        let archive=root.appendingPathComponent("Nord Program Sources/"+report.sourceArchiveID)
        assert(try! Data(contentsOf:archive.appendingPathComponent("program.ns4p"))==raw)
        assert(try! Data(contentsOf:archive.appendingPathComponent("program.uwknord"))==bytes)
        let copy=patch.duplicate(),copyReport=copy.deconstruction!
        let copyIDs=Dictionary(uniqueKeysWithValues:copyReport.sources.compactMap{source -> (String,UUID)? in source.destinationLayerID.map{(source.id,$0)}})
        assert(copyReport.reviewedSharedGraphPlan(sourceLayerIDs:copyIDs)==copy.sharedProcessingGraph)
        let library=try SetlistLibrary(root:root.appendingPathComponent("SharedReviewCopies"))
        var copiedSetlist=Setlist();copiedSetlist.patches=[copy]
        let savedCopy=try library.save(copiedSetlist),loadedCopy=try library.load(id:savedCopy.id)
        assert(loadedCopy.patches[0].deconstruction==copyReport && loadedCopy.patches[0].sharedProcessingGraph==copy.sharedProcessingGraph)
        let portable = try SetlistShare.make(store.setlist)
        let portablePatch = portable.content.setlist.patches[store.selected]
        assert(portablePatch.deconstruction == nil && portablePatch.sharedProcessingGraph == graph)
        assert(portable.content.warnings.contains(where: { $0.contains("Original source archives") }))
        assert(store.patch.deconstruction == report)
        _ = try SetlistShare.decode(SetlistShare.encode(portable))
        var versioned=store.setlist;versioned.version=12;rejected{try versioned.validate()}
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start();defer{store.stopAudio()}
        func pulse(_ host:PerformanceStore,_ channel:Int)throws->Double {
            host.panic();for _ in 0..<16 {_ = try host.audio.offlineBlock()}
            host.audio.externalRack!.noteOn(channel:channel,key:60,pitch:60,velocity:0.7)
            var sum=0.0
            for _ in 0..<32 {let out=try host.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(out.frameLength) {let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}}
            return sum
        }
        let first=try pulse(store,0),second=try pulse(store,1),pianoEnergy=try pulse(store,2),missing=try pulse(store,3)
        assert(first>0.00001 && second>0.00001 && pianoEnergy>0.00001 && missing<1e-12)
        assert(store.audio.externalRack!.debugSharedProcessingEffectCount==2)
        var bypass=graph;let index=bypass.stages.firstIndex{$0.id==nativeChain}!;bypass.stages[index].rack.effects[0].enabled=false
        assert(store.setSharedProcessingGraph(bypass));let dry=try pulse(store,0),unaffected=try pulse(store,2)
        assert(abs(first/dry-1)>0.05 && abs(unaffected/pianoEnergy-1)<0.05,"Native shared processing affects organ inputs but not the piano's direct rotary input")
        let currentIDs=Dictionary(uniqueKeysWithValues:store.patch.deconstruction!.sources.compactMap{source -> (String,UUID)? in source.destinationLayerID.map{(source.id,$0)}})
        assert(store.patch.deconstruction!.reviewedSharedGraphPlan(sourceLayerIDs:currentIDs) != store.patch.sharedProcessingGraph,"Saved report must distinguish current native edits from import provenance")
        assert(store.setSharedProcessingGraph(graph));store.moveLayer(0,2)
        let moved=try pulse(store,2);assert(abs(moved/first-1)<0.08)
        store.save();store.stopAudio()
        let reopened=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json"))).upgraded();assert(reopened.patches[store.selected].deconstruction?.reviewedSharedGraph==report.reviewedSharedGraph)
        let restarted=PerformanceStore();try restarted.audio.prepareOffline();restarted.start();defer{restarted.stopAudio()}
        let restored=try pulse(restarted,2);assert(abs(restored/first-1)<0.08)
        assert(restarted.patch.deconstruction?.reviewedSharedGraph != nil && restarted.audio.externalRack!.debugSharedProcessingEffectCount==2)
        print("PASS reviewed Nord shared graph: explicit processors/inputs/ack, immutable original components/bytes, CAS removal, unsupported/unknown rejection, partial selection, fresh-library admission, separate chain/rotary paths, native audio and independent effects, stable mapped IDs through local copy/reorder/restart, portable native graph with original archives only in the local show, schema admission and changed-graph provenance")
    }
}
