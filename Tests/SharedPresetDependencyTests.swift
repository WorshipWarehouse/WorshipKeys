import Foundation

@main struct SharedPresetDependencyTests {
    @MainActor static func main()throws {
        let store=PerformanceStore();store.setlist=TestFixtures.setlist();try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start();defer{store.stopAudio()}
        func pulse(_ channel:Int)throws->Double {
            store.panic();for _ in 0..<16 {_ = try store.audio.offlineBlock()}
            store.audio.externalRack!.noteOn(channel:channel,key:60,pitch:60,velocity:0.7)
            var sum=0.0
            for _ in 0..<32 {let block=try store.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(block.frameLength) {let x=Double(block.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}}
            return sum
        }
        for i in 0..<2 {var l=store.patch.layers[i];l.channelSettings.audioRouting=StripAudioRouting(mainOutput:false);store.commitLayer(i,l)}
        var fx=AudioEffect.factoryDefault(kind:9);fx.parameters=[-6]
        let a=SharedProcessingStage(name:"Shared first",rack:ImportedRack(effects:[fx]),mainOutput:false,inputs:store.patch.layers.prefix(2).map{.init(layerID:$0.id,level:1)})
        let b=SharedProcessingStage(name:"Shared second",rack:ImportedRack(effects:[fx]),inputs:[])
        let graph=SharedProcessingGraphPlan(stages:[a,b],connections:[.init(fromStageID:a.id,toStageID:b.id,level:1)])
        assert(store.setSharedProcessingGraph(graph));let original=try pulse(0)
        assert(store.saveSoundToLibrary(store.patch.layers[0],index:0))
        let entry=store.librarySounds.last!,dependency=entry.sharedProcessing!
        assert(dependency.stages.count==2 && dependency.stages.flatMap(\.inputs).allSatisfy{$0.layerID==entry.layer!.id})
        assert(dependency.stages.flatMap(\.inputs).count==1,"Other instruments cannot become hidden preset sources")
        let otherOriginal=store.patch.layers[1]
        store.choose(1)
        let baselinePatch=store.patch
        let audition=store.auditionLibrarySound(3,entry.layer!,sharedProcessing:dependency)!
        assert(store.patch.sharedProcessingGraph==nil && store.patch.layers==baselinePatch.layers)
        // Audition uses an explicit isolated 0.6 fader; its shared chain must be audible.
        let preview=try pulse(3);assert(preview>0.000001)
        store.endAudition(audition)
        assert(store.audio.externalRack!.debugSharedProcessingPlan==nil && store.patch.layers==baselinePatch.layers)
        store.addLibrarySound(entry,index:3)
        assert(store.patch.sharedProcessingGraph?.stages.count==2 && store.patch.layers[3].loaded)
        let loaded=try pulse(3);assert(abs(loaded/original-1)<0.06,"Standalone saved sound must retain shared-bus playback, not become silent")
        let firstIDs=Set(store.patch.sharedProcessingGraph!.stages.map(\.id))
        store.addLibrarySound(entry,index:4)
        assert(store.patch.sharedProcessingGraph?.stages.count==4)
        let second=try pulse(4);assert(abs(second/original-1)<0.06)
        let allIDs=Set(store.patch.sharedProcessingGraph!.stages.map(\.id));assert(allIDs.count==4 && firstIDs.isSubset(of:allIDs))
        for _ in 0..<6 {store.addLibrarySound(entry,index:3);assert(store.patch.sharedProcessingGraph?.stages.count==4,"Replacing a standalone sound must not leak orphan bus copies")}
        let fourth=try pulse(4);assert(abs(fourth/second-1)<0.05,"Replacing another preset cannot mutate this copy")
        let plainLayer=TestFixtures.layer(0),plain=LibrarySound(id:"plain-generated",name:plainLayer.name,collection:"Generated",sound:plainLayer.external,layer:plainLayer)
        store.addLibrarySound(plain,index:3);assert(store.patch.sharedProcessingGraph?.stages.count==2)
        let retained=try pulse(4);assert(abs(retained/second-1)<0.05)
        var invalid=entry;invalid.sharedProcessing!.stages[0].inputs[0].layerID=UUID()
        let before=store.patch.layers
        store.addLibrarySound(invalid,index:4);assert(store.patch.layers==before)
        assert(store.librarySounds.first{$0.id==entry.id}==entry,"Live graph changes must not mutate the saved preset")
        store.choose(0);assert(store.patch.layers[1]==otherOriginal && store.patch.sharedProcessingGraph==graph)
        store.save();store.stopAudio()
        let restarted=PerformanceStore();assert(restarted.librarySounds.first{$0.id==entry.id}?.sharedProcessing==dependency)
        try restarted.audio.prepareOffline();restarted.start();defer{restarted.stopAudio()}
        restarted.choose(1);assert(restarted.audio.externalRack!.debugSharedProcessingEffectCount==2)
        print("PASS standalone shared presets: captured downstream dependency without hidden instruments, audition/cancel restoration, real playback, independent copies, bounded repeated replacement, unrelated routes retained, malformed rejection and restart")
    }
}
