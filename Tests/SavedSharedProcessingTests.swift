import Foundation

@main struct SavedSharedProcessingTests {
    enum Rejected:Error {case planned}
    @MainActor static func main()throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let store=PerformanceStore();store.setlist=TestFixtures.setlist()
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        defer{store.stopAudio()}
        let rack=store.audio.externalRack!
        func pulse(_ host:PerformanceStore,_ channel:Int)throws->Double {
            host.panic()
            for _ in 0..<16 {_ = try host.audio.offlineBlock()}
            host.audio.externalRack!.noteOn(channel:channel,key:60,pitch:60,velocity:0.7,sourceID:123)
            var sum=0.0
            for _ in 0..<32 {let block=try host.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(block.frameLength) {let x=Double(block.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}}
            return sum
        }
        let dry=try pulse(store,0)
        for i in 0..<2 {var layer=store.patch.layers[i];layer.channelSettings.audioRouting=StripAudioRouting(mainOutput:false);store.commitLayer(i,layer)}
        let ids=Array(store.patch.layers.prefix(2)).map(\.id)
        var gain=AudioEffect.factoryDefault(kind:9);gain.parameters=[-6]
        let stage=SharedProcessingStage(name:"Shared organ processing",rack:ImportedRack(effects:[gain]),returnLevel:0.5,inputs:[.init(layerID:ids[0],level:1),.init(layerID:ids[1],level:0.25)])
        assert(store.setSharedProcessing(stage) && store.patch.sharedProcessing==stage)
        let first=try pulse(store,0);assert(abs(first/dry-pow(10,-6.0/10)*0.25)<0.01)
        let quiet=try pulse(store,1);assert(quiet>0 && quiet<first*0.1)
        assert(rack.debugSharedProcessingEffectCount==1 && rack.debugSharedProcessingDestination(channel:0)==rack.debugSharedProcessingDestination(channel:1))
        store.moveLayer(0,1)
        assert(store.patch.layers[1].id==ids[0] && store.patch.sharedProcessing==stage)
        let moved=try pulse(store,1);assert(abs(moved/first-1)<0.05,"Send follows layer identity, not the old position")
        let movedQuiet=try pulse(store,0);assert(abs(movedQuiet/quiet-1)<0.05)
        var setlist=store.setlist;try setlist.validate()
        let encoded=try JSONEncoder().encode(setlist)
        let reopened=try JSONDecoder().decode(Setlist.self,from:encoded).upgraded()
        assert(reopened.patches[0].sharedProcessing==stage)
        let copy=store.patch.duplicate()
        assert(copy.sharedProcessing?.id != stage.id && copy.sharedProcessing?.rack==stage.rack)
        assert(copy.sharedProcessing!.inputs[0].layerID==copy.layers[1].id && copy.sharedProcessing!.inputs[1].layerID==copy.layers[0].id)
        var copied=Setlist();copied.patches=[copy];try copied.validate()
        // Portable import assigns new IDs when the receiving library already
        // contains these strips. Shared sends must follow the imported copies.
        let library=try SetlistLibrary(root:root.appendingPathComponent("SharedStageShares"))
        _ = try library.save(store.setlist)
        let package=try SetlistShare.make(store.setlist)
        let shared=try SetlistShare.preview(package,library:library)
        let sharedPatch=shared.setlist.patches[0]
        assert(sharedPatch.sharedProcessing!.id != stage.id)
        assert(sharedPatch.sharedProcessing!.inputs[0].layerID==sharedPatch.layers[1].id)
        assert(sharedPatch.sharedProcessing!.inputs[1].layerID==sharedPatch.layers[0].id)
        assert(sharedPatch.sharedProcessing!.rack==stage.rack)
        let sharedID=try SetlistShare.saveToLibrary(shared,library:library)
        let sharedReload=try library.load(id:sharedID)
        assert(sharedReload.patches[0].sharedProcessing==sharedPatch.sharedProcessing)
        // Invalid proposals never change the authored document or active sound.
        var invalid=stage;invalid.inputs[0].level = .nan
        assert(!store.setSharedProcessing(invalid) && store.patch.sharedProcessing==stage)
        invalid=stage;invalid.inputs.append(stage.inputs[0]);assert(!store.setSharedProcessing(invalid))
        invalid=stage;invalid.inputs[0].layerID=UUID();assert(!store.setSharedProcessing(invalid))
        invalid=stage;invalid.returnLevel=1.1;assert(!store.setSharedProcessing(invalid))
        invalid=stage;invalid.rack=ImportedRack(mainStageUnityControllers:true,effects:[gain]);assert(!store.setSharedProcessing(invalid))
        // New semantic data cannot masquerade as an older supported schema.
        setlist.version=10
        do {try setlist.validate();assertionFailure("New shared routing accepted in old schema")}catch{}
        setlist.patches[0].sharedProcessing=nil;try setlist.validate()
        let legacy=try JSONDecoder().decode(Setlist.self,from:JSONEncoder().encode(setlist)).upgraded()
        assert(legacy.version==11 && legacy.patches[0].sharedProcessing==nil)
        var replacement=stage;replacement.rack.effects.append(gain)
        rack.debugGraphFault={if case .graphConnected=$0 {return Rejected.planned};return nil}
        assert(!store.setSharedProcessing(replacement));rack.debugGraphFault=nil
        assert(store.patch.sharedProcessing==stage && rack.lastGraphFailure?.rollbackSucceeded==true)
        let retained=try pulse(store,1);assert(abs(retained/first-1)<0.05)
        // Replacing a strip identity preserves its authored stage relationship.
        var renamed=store.patch.layers[1];renamed.id=UUID();renamed.name="Replacement identity"
        store.commitLayer(1,renamed)
        assert(store.patch.sharedProcessing?.inputs[0].layerID==renamed.id)
        try store.setlist.validate()
        store.save();store.stopAudio()
        let saved=try Data(contentsOf:root.appendingPathComponent("setlist.json"))
        let disk=try JSONDecoder().decode(Setlist.self,from:saved).upgraded()
        assert(disk.patches[0].sharedProcessing==store.patch.sharedProcessing)
        let restarted=PerformanceStore()
        assert(!restarted.sessionRecoveryRequired && restarted.patch.sharedProcessing==store.patch.sharedProcessing)
        try restarted.audio.prepareOffline();restarted.start();defer{restarted.stopAudio()}
        let recovered=try pulse(restarted,1);assert(abs(recovered/first-1)<0.05,"Restart must restore the shared chain and all stable-ID sends")
        assert(restarted.audio.externalRack!.debugSharedProcessingEffectCount==1)
        // Switching to a patch with no stage disables all sends and its return.
        restarted.choose(1)
        assert(restarted.patch.sharedProcessing==nil && restarted.audio.externalRack!.debugSharedProcessingRack==nil)
        restarted.choose(0)
        let recalled=try pulse(restarted,1);assert(abs(recalled/first-1)<0.05)
        assert(restarted.setSharedProcessing(nil) && restarted.patch.sharedProcessing==nil)
        let removed=try pulse(restarted,1);assert(removed<1e-12,"Removing a saved stage cannot expose unprocessed dry audio")
        print("PASS saved shared processing: stable-ID sends, reordered independent playback, duplicate IDs, portable identity collisions, round trip, schema admission, invalid/fault rollback, replacement identity, restart, patch recall and removal without dry fallback")
    }
}
