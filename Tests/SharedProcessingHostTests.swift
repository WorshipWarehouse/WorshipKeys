import Foundation

@main struct SharedProcessingHostTests {
    enum Rejected:Error {case planned}
    @MainActor static func main()throws {
        let store=PerformanceStore();store.setlist=TestFixtures.setlist()
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        defer{store.stopAudio()}
        let rack=store.audio.externalRack!
        func energy(_ blocks:Int=32)throws->Double {
            var sum=0.0
            for _ in 0..<blocks {let out=try store.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(out.frameLength) {let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}}
            return sum
        }
        func pulse(_ channel:Int)throws->Double {
            store.panic();_ = try energy(16)
            rack.noteOn(channel:channel,key:60,pitch:60,velocity:0.7,sourceID:123)
            return try energy()
        }
        var gain=AudioEffect.factoryDefault(kind:9);gain.parameters=[-6]
        let first=ImportedRack(effects:[gain])
        assert(ExternalInstrumentRack.supportsSharedProcessing(first))
        assert(rack.debugSharedProcessingNodeCount==0 && !rack.sharedProcessingSend(channel:0,level:1))
        let dry=try pulse(0),oldUnit=rack.unit(channel:0)
        assert(dry>0.001)
        rack.debugGraphFault={if case .graphConnected=$0 {return Rejected.planned};return nil}
        do {try rack.configureSharedProcessing(first);assertionFailure("Injected shared graph install succeeded")}catch{}
        rack.debugGraphFault=nil
        assert(rack.debugSharedProcessingNodeCount==0 && rack.unit(channel:0)===oldUnit && store.audio.running && rack.lastGraphFailure?.rollbackSucceeded==true)
        let retained=try pulse(0);assert(abs(retained/dry-1)<0.05,"Rejected graph must retain real dry playback")
        try rack.configureSharedProcessing(first)
        assert(rack.debugSharedProcessingEffectCount==1 && rack.debugSharedProcessingNodeCount==7)
        assert(rack.debugSharedProcessingDestination(channel:0)==rack.debugSharedProcessingDestination(channel:1))
        assert(rack.debugSharedProcessingDestination(channel:15)==nil && !rack.sharedProcessingSend(channel:15,level:1),"Tonic is not an implicit shared-stage input")
        for channel in 0..<2 {
            rack.routing(channel:channel,StripAudioRouting(mainOutput:false,sharedHallSend:0))
            assert(rack.sharedProcessingSend(channel:channel,level:1))
        }
        let wet=try pulse(0),second=try pulse(1)
        assert(abs(wet/dry-pow(10.0,-6.0/10))<0.025 && second>0.001,"Both inputs must render through the one -6 dB shared gain, without duplicate dry paths")
        let destination=rack.debugSharedProcessingDestination(channel:0),generation=rack.graphGeneration,restorations=rack.samplerRestorationCount
        var quieter=first;quieter.effects[0].parameters=[-12]
        try rack.configureSharedProcessing(quieter,level:0.5)
        assert(rack.graphGeneration==generation && rack.samplerRestorationCount==restorations && rack.debugSharedProcessingDestination(channel:0)==destination)
        let changed=try pulse(0);assert(abs(changed/wet-pow(10.0,-6.0/10)*0.25)<0.025)
        do {
            try rack.withGraphChanges(capturingControls:true) {
                try rack.configureSharedProcessing(first,level:0.2)
                assert(rack.sharedProcessingSend(channel:0,level:0.3))
                throw Rejected.planned
            }
        }catch{}
        assert(rack.debugSharedProcessingRack==quieter && rack.debugSharedProcessingReturn==0.5)
        let restored=try pulse(0);assert(abs(restored/changed-1)<0.05,"Control rollback restores processor, return and send")
        store.setGain(0,0);let muted=try pulse(0);assert(muted<1e-12)
        store.setGain(0,0.4);assert(rack.sharedProcessingSend(channel:0,level:0))
        let noSend=try pulse(0),otherSend=try pulse(1);assert(noSend<1e-12 && abs(otherSend/second-pow(10.0,-6.0/10)*0.25)<0.01,"Each post-fader send remains independent")
        assert(rack.sharedProcessingSend(channel:0,level:1))
        var invalid=first;invalid.effects[0].parameters=[.nan]
        for value in [invalid,ImportedRack(effects:Array(repeating:gain,count:13)),ImportedRack(mainStageUnityControllers:true,effects:[gain])] {
            do {try rack.configureSharedProcessing(value);assertionFailure("Invalid/unsupported shared rack accepted")}catch{}
        }
        assert(!rack.sharedProcessingSend(channel:0,level:.nan) && !rack.sharedProcessingSend(channel:0,level:1.1))
        assert(rack.debugSharedProcessingRack==quieter && rack.debugSharedProcessingDestination(channel:0)==destination)
        // More than three processors remain a single ordered shared stage.
        let rotor=NordProgram.correlate("rotary",["on":true,"stop":false,"fast":true,"drive":"2.9"])!.effect
        var verb=AudioEffect.factoryDefault(kind:13);verb.parameters![7]=0;verb.parameters![8]=1
        var delay=AudioEffect.factoryDefault(kind:3);delay.parameters![0]=0.4;delay.parameters![3]=0.3
        let multi=ImportedRack(effects:[gain,delay,verb,rotor])
        try rack.configureSharedProcessing(multi,level:0.7)
        assert(rack.debugSharedProcessingEffectCount==4 && rack.debugSharedProcessingNodeCount==10 && rack.debugSharedProcessingReturn==0.7)
        assert(rack.debugSharedProcessingDestination(channel:0)==rack.debugSharedProcessingDestination(channel:1))
        let processed=try pulse(1);assert(processed>0.001)
        // A new voice joins the same stage, not a fresh copy of its processors.
        assert(store.audio.configure(4,TestFixtures.layer(1,gain:0.35)))
        store.audio.gain(4,0.35,seconds:0)
        assert(rack.sharedProcessingSend(channel:4,level:1) && rack.debugSharedProcessingDestination(channel:4)==rack.debugSharedProcessingDestination(channel:0))
        rack.routing(channel:4,StripAudioRouting(mainOutput:false,sharedHallSend:0))
        let late=try pulse(4);assert(late>0.001 && rack.debugSharedProcessingEffectCount==4)
        rack.panic(4);_ = try energy(4)
        try rack.configureSharedProcessing(nil)
        let tail=try energy(32)
        assert(tail>0.000001 && rack.debugSharedProcessingRack==nil && rack.debugSharedProcessingReturn==0,"Removing the stage retains its bounded processor tail without an unprocessed input bypass")
        assert(!rack.sharedProcessingSend(channel:0,level:1))
        store.panic();_ = try energy(4);let cleared=try energy(32)
        assert(sqrt(cleared/Double(32*512*2))<0.00001)
        // Protect the currently active shared graph from tail-cap eviction while
        // a replacement transaction is still rollback-eligible.
        for count in 1...3 {try rack.configureSharedProcessing(ImportedRack(effects:Array(repeating:gain,count:count)))}
        let accepted=rack.debugSharedProcessingRack,acceptedID=rack.debugSharedProcessingDestination(channel:1)
        let beforeFailure=try pulse(1);assert(beforeFailure>0.00001)
        rack.debugGraphFault={if case .graphConnected=$0 {return Rejected.planned};return nil}
        do {try rack.configureSharedProcessing(multi);assertionFailure("Replacement fault ignored")}catch{}
        rack.debugGraphFault=nil
        assert(rack.lastGraphFailure?.rollbackSucceeded==true && rack.debugSharedProcessingRack==accepted && rack.debugSharedProcessingDestination(channel:1)==acceptedID)
        let afterFailure=try pulse(1);assert(abs(afterFailure/beforeFailure-1)<0.05)
        store.panic();rack.debugExpireRetiredTails()
        try rack.configureSharedProcessing(first)
        assert(rack.debugRetiredTailCount<=2 && rack.debugSharedProcessingEffectCount==1)
        print("PASS shared processing host: two independent post-fader inputs, one ordered stage beyond three slots, live controls, first/replacement/control rollback, bounded tails, Panic, late voice attachment, tonic isolation and no absent-stage dry fallback")
    }
}
