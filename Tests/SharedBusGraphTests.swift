import Foundation

@main struct SharedBusGraphTests {
    enum Rejected:Error {case planned}
    @MainActor static func main()throws {
        let store=PerformanceStore();store.setlist=TestFixtures.setlist()
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        defer{store.stopAudio()}
        let rack=store.audio.externalRack!
        func pulse(_ host:PerformanceStore,_ channel:Int)throws->Double {
            host.panic();for _ in 0..<16 {_ = try host.audio.offlineBlock()}
            host.audio.externalRack!.noteOn(channel:channel,key:60,pitch:60,velocity:0.7,sourceID:12)
            return try energy(host)
        }
        func energy(_ host:PerformanceStore,_ blocks:Int=32)throws->Double {
            var sum=0.0
            for _ in 0..<blocks {let out=try host.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(out.frameLength) {let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}}
            return sum
        }
        let dry0=try pulse(store,0),dry1=try pulse(store,1)
        for i in 0..<2 {var layer=store.patch.layers[i];layer.channelSettings.audioRouting=StripAudioRouting(mainOutput:false);store.commitLayer(i,layer)}
        var gain6=AudioEffect.factoryDefault(kind:9);gain6.parameters=[-6]
        var gain12=gain6;gain12.parameters=[-12]
        let a=SharedProcessingStage(name:"Organ chain",rack:ImportedRack(effects:[gain6]),mainOutput:false,inputs:[.init(layerID:store.patch.layers[0].id,level:1)])
        let b=SharedProcessingStage(name:"Rotary destination",rack:ImportedRack(effects:[gain12]),inputs:[.init(layerID:store.patch.layers[1].id,level:0.5),.init(layerID:store.patch.layers[4].id,level:0.3)])
        let serial=SharedProcessingGraphPlan(stages:[a,b],connections:[.init(fromStageID:a.id,toStageID:b.id,level:1)])
        assert(serial.valid(layers:store.patch.layers) && store.setSharedProcessingGraph(serial))
        assert(rack.debugSharedProcessingEffectCount==2 && store.patch.sharedProcessing==nil)
        let routed0=try pulse(store,0),routed1=try pulse(store,1)
        assert(abs(routed0/dry0-pow(10,-18.0/10))<0.002,"Source 0 traverses A then B, without a duplicated direct A return")
        assert(abs(routed1/dry1-pow(10,-12.0/10)*0.25)<0.002,"Source 1 enters B directly, bypassing A")
        assert(rack.debugSharedProcessingDestination(channel:0,stageID:a.id)==rack.debugSharedProcessingDestination(channel:1,stageID:a.id))
        assert(rack.debugSharedProcessingDestination(channel:0,stageID:b.id)==rack.debugSharedProcessingDestination(channel:1,stageID:b.id))
        assert(rack.debugSharedProcessingDestination(channel:0,stageID:a.id) != rack.debugSharedProcessingDestination(channel:0,stageID:b.id))
        assert(rack.debugSharedProcessingDestination(channel:15,stageID:b.id)==nil && !rack.sharedProcessingSend(channel:15,stageID:b.id,level:1))
        let generation=rack.graphGeneration,sampler=rack.unit(channel:0)
        var controls=serial;controls.connections[0].level=0.5
        assert(store.setSharedProcessingGraph(controls) && rack.graphGeneration==generation && rack.unit(channel:0)===sampler)
        let lowered=try pulse(store,0),unchanged=try pulse(store,1)
        assert(abs(lowered/routed0-0.25)<0.02 && abs(unchanged/routed1-1)<0.05,"Changing a bus link must not change a direct input to the downstream bus")
        controls.stages[0].mainOutput=true
        assert(store.setSharedProcessingGraph(controls) && rack.graphGeneration==generation)
        let both=try pulse(store,0)
        assert(abs(both/dry0-pow(pow(10,-6.0/20)+0.5*pow(10,-18.0/20),2))<0.01,"Main output and downstream send are independently controlled")
        assert(store.setSharedProcessingGraph(serial))
        do {
            try store.audio.withGraphChanges {
                try store.audio.configureSharedProcessingGraph(controls,layers:store.patch.layers)
                throw Rejected.planned
            }
        }catch{}
        assert(rack.debugSharedProcessingPlan==serial)
        let controlRollback=try pulse(store,0);assert(abs(controlRollback/routed0-1)<0.05)
        // Invalid topology is rejected even if a cycle's gain is currently zero.
        var invalid=serial;invalid.connections.append(.init(fromStageID:b.id,toStageID:a.id,level:0))
        assert(!store.setSharedProcessingGraph(invalid))
        invalid=serial;invalid.connections.append(invalid.connections[0]);assert(!store.setSharedProcessingGraph(invalid))
        invalid=serial;invalid.connections[0].toStageID=UUID();assert(!store.setSharedProcessingGraph(invalid))
        invalid=serial;invalid.connections[0].toStageID=a.id;assert(!store.setSharedProcessingGraph(invalid))
        invalid=serial;invalid.connections[0].level = .nan;assert(!store.setSharedProcessingGraph(invalid))
        invalid=serial;invalid.stages.append(a);assert(!store.setSharedProcessingGraph(invalid))
        invalid=serial;invalid.stages=Array(repeating:a,count:9);assert(!invalid.structurallyValid)
        invalid=serial;invalid.stages=(0..<5).map{_ in SharedProcessingStage(name:"Budget",rack:ImportedRack(effects:Array(repeating:gain6,count:12)),inputs:[])};invalid.connections=[];assert(!invalid.structurallyValid)
        assert(store.patch.sharedProcessingGraph==serial && rack.debugSharedProcessingPlan==serial)
        // Structural replacement failure retains the complete shared graph once.
        var independent=serial;independent.connections=[];independent.stages[0].mainOutput=true
        rack.debugGraphFault={if case .graphConnected=$0 {return Rejected.planned};return nil}
        assert(!store.setSharedProcessingGraph(independent));rack.debugGraphFault=nil
        assert(rack.lastGraphFailure?.rollbackSucceeded==true && rack.debugSharedProcessingPlan==serial)
        let retained=try pulse(store,0);assert(abs(retained/routed0-1)<0.05)
        assert(store.setSharedProcessingGraph(independent))
        let separate=try pulse(store,0);assert(abs(separate/dry0-pow(10,-6.0/10))<0.01)
        assert(store.setSharedProcessingGraph(serial))
        var late=TestFixtures.layer(1,gain:0.35);late.id=store.patch.layers[4].id;late.channelSettings.audioRouting=StripAudioRouting(mainOutput:false)
        store.commitLayer(4,late)
        let lateEnergy=try pulse(store,4);assert(abs(lateEnergy/routed1-0.36)<0.03 && rack.debugSharedProcessingEffectCount==2)
        store.moveLayer(0,1)
        let moved=try pulse(store,1);assert(abs(moved/routed0-1)<0.05)
        let duplicated=store.patch.duplicate(),copy=duplicated.sharedProcessingGraph!
        assert(Set(copy.stages.map(\.id)).isDisjoint(with:Set(serial.stages.map(\.id))))
        assert(copy.connections[0].fromStageID==copy.stages[0].id && copy.connections[0].toStageID==copy.stages[1].id)
        assert(copy.stages[0].inputs[0].layerID==duplicated.layers[1].id)
        var check=store.setlist;try check.validate()
        let reopened=try JSONDecoder().decode(Setlist.self,from:JSONEncoder().encode(check)).upgraded();assert(reopened.patches[0].sharedProcessingGraph==serial)
        check.version=11
        do {try check.validate();assertionFailure("Multi-bus semantics accepted as schema 11")}catch{}
        check=store.setlist;check.patches[0].sharedProcessing=a
        do {try check.validate();assertionFailure("Two competing shared routing authorities accepted")}catch{}
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let library=try SetlistLibrary(root:root.appendingPathComponent("SharedGraphCopies"));_ = try library.save(store.setlist)
        let share=try SetlistShare.preview(SetlistShare.make(store.setlist),library:library)
        let shared=share.setlist.patches[0].sharedProcessingGraph!
        assert(shared.connections[0].fromStageID==shared.stages[0].id && shared.connections[0].toStageID==shared.stages[1].id)
        assert(shared.stages[0].inputs[0].layerID==share.setlist.patches[0].layers[1].id)
        assert(Set(shared.stages.map(\.id)).isDisjoint(with:Set(serial.stages.map(\.id))))
        store.save();store.stopAudio()
        let restarted=PerformanceStore();try restarted.audio.prepareOffline();restarted.start();defer{restarted.stopAudio()}
        assert(restarted.patch.sharedProcessingGraph==serial)
        let recovered=try pulse(restarted,1);assert(abs(recovered/routed0-1)<0.05)
        // Upstream reverb continues through its downstream processor after graph
        // retirement. The whole connected graph is one bounded tail ownership unit.
        var tailPlan=serial,verb=AudioEffect.factoryDefault(kind:13);verb.parameters![7]=0;verb.parameters![8]=1
        tailPlan.stages[0].rack=ImportedRack(effects:[verb]);tailPlan.stages[0].inputs=[.init(layerID:restarted.patch.layers[1].id,level:1)]
        assert(restarted.setSharedProcessingGraph(tailPlan))
        _ = try pulse(restarted,1);restarted.audio.externalRack!.panic(1)
        assert(restarted.setSharedProcessingGraph(nil));let tail=try energy(restarted);assert(tail>0.000001)
        restarted.panic();_ = try energy(restarted,4);let cleared=try energy(restarted)
        assert(sqrt(cleared/Double(32*512*2))<0.00001)
        assert(restarted.audio.externalRack!.debugSharedProcessingPlan==nil)
        print("PASS shared bus graph: serial/direct/parallel input paths, one processor per stage, independent link and main levels, live/control/structural rollback, invalid graph rejection, late voice, stable layer/stage links through reorder/duplicate/share/restart, bounded downstream tails and tonic isolation")
    }
}
