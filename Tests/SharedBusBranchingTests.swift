import Foundation

@main struct SharedBusBranchingTests {
    @MainActor static func main()throws {
        let store=PerformanceStore();store.setlist=TestFixtures.setlist()
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start();defer{store.stopAudio()}
        func pulse()throws->Double {
            store.panic();for _ in 0..<16 {_ = try store.audio.offlineBlock()}
            store.audio.externalRack!.noteOn(channel:0,key:60,pitch:60,velocity:0.7)
            var sum=0.0
            for _ in 0..<32 {let out=try store.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(out.frameLength) {let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}}
            return sum
        }
        let dry=try pulse(),id=store.patch.layers[0].id
        var layer=store.patch.layers[0];layer.channelSettings.audioRouting=StripAudioRouting(mainOutput:false);store.commitLayer(0,layer)
        func gain(_ db:Float)->AudioEffect {var effect=AudioEffect.factoryDefault(kind:9);effect.parameters=[db];return effect}
        let a=SharedProcessingStage(name:"Branch A",rack:ImportedRack(effects:[gain(-6)]),mainOutput:false,inputs:[.init(layerID:id,level:1)])
        let b=SharedProcessingStage(name:"Branch B",rack:ImportedRack(effects:[gain(-12)]),mainOutput:false,inputs:[.init(layerID:id,level:0.5)])
        let c=SharedProcessingStage(name:"Sum C",rack:ImportedRack(effects:[gain(0)]),inputs:[.init(layerID:id,level:0.25)])
        var plan=SharedProcessingGraphPlan(stages:[a,b,c],connections:[.init(fromStageID:a.id,toStageID:c.id,level:1),.init(fromStageID:b.id,toStageID:c.id,level:0.5)])
        assert(store.setSharedProcessingGraph(plan))
        let amplitude=pow(10,-6.0/20)+0.25*pow(10,-12.0/20)+0.25
        let merged=try pulse();assert(abs(merged/dry-amplitude*amplitude)<0.015,"Two upstream buses and a direct strip send must sum once at the downstream processor")
        let rack=store.audio.externalRack!,generation=rack.graphGeneration
        plan.stages.reverse();plan.connections.reverse()
        assert(store.setSharedProcessingGraph(plan) && rack.graphGeneration==generation)
        let reordered=try pulse();assert(abs(reordered/merged-1)<0.05,"Graph identity follows stage/link IDs, not serialized array order")
        let aIndex=plan.stages.firstIndex{$0.id==a.id}!
        plan.stages[aIndex].returnLevel=0;assert(store.setSharedProcessingGraph(plan))
        let remainingAmplitude=0.25*pow(10,-12.0/20)+0.25
        let isolated=try pulse();assert(abs(isolated/dry-remainingAmplitude*remainingAmplitude)<0.01)
        // Verify the declared stage and total processor budgets through actual
        // native graph compilation/rendering, rather than only validation flags.
        var eight=(0..<8).map{SharedProcessingStage(name:"Bus \($0+1)",rack:ImportedRack(effects:[gain(-6)]),mainOutput:$0==7,inputs:$0==0 ? [.init(layerID:id,level:1)]:[])}
        var maximum=SharedProcessingGraphPlan(stages:eight,connections:(0..<7).map{.init(fromStageID:eight[$0].id,toStageID:eight[$0+1].id,level:1)})
        assert(store.setSharedProcessingGraph(maximum) && rack.debugSharedProcessingEffectCount==8)
        let deep=try pulse(),expected=pow(10,-48.0/10);assert(abs(deep/dry/expected-1)<0.06)
        maximum.connections.append(.init(fromStageID:eight[7].id,toStageID:eight[0].id,level:0));assert(!store.setSharedProcessingGraph(maximum))
        eight=(0..<4).map{SharedProcessingStage(name:"Twelve processors \($0+1)",rack:ImportedRack(effects:Array(repeating:gain(0),count:12)),mainOutput:$0==3,inputs:$0==0 ? [.init(layerID:id,level:1)]:[])}
        maximum=SharedProcessingGraphPlan(stages:eight,connections:(0..<3).map{.init(fromStageID:eight[$0].id,toStageID:eight[$0+1].id,level:1)})
        assert(store.setSharedProcessingGraph(maximum) && rack.debugSharedProcessingEffectCount==48)
        let capacity=try pulse();assert(abs(capacity/dry-1)<0.06)
        // A real schema-11 singleton retains its ID, parameters and sends; it
        // becomes one effective stage without inventing a second graph authority.
        var old=store.setlist,single=a;single.mainOutput=nil
        old.version=11;old.patches[0].sharedProcessingGraph=nil;old.patches[0].sharedProcessing=single
        let migrated=try JSONDecoder().decode(Setlist.self,from:JSONEncoder().encode(old)).upgraded()
        assert(migrated.version==13 && migrated.patches[0].sharedProcessing==single && migrated.patches[0].sharedProcessingGraph==nil)
        assert(migrated.patches[0].effectiveSharedProcessing==SharedProcessingGraphPlan(stages:[single]))
        old.patches[0].sharedProcessing!.mainOutput=false
        do {try old.validate();assertionFailure("New main-output semantics accepted in schema 11")}catch{}
        print("PASS shared bus branching: coherent multi-upstream/direct summing, stage/link order independence, isolated returns, eight-bus native depth, 48-processor native budget, zero-level feedback rejection and exact schema-11 singleton migration")
    }
}
