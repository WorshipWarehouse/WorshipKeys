import Foundation

@main struct StripRoutingTests {
    @MainActor static func main()throws {
        let store=PerformanceStore();store.setlist=TestFixtures.setlist()
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        defer{store.stopAudio()}
        let rack=store.audio.externalRack!,root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        var layer=store.patch.layers[0];layer.gain=0.4;layer.pan = -1;store.commitLayer(0,layer)
        let original=store.patch.layers[0],other=store.patch.layers[1],unit=rack.unit(channel:0),generation=rack.graphGeneration
        let sharedID=rack.debugSharedHallDestination(channel:0)
        assert(sharedID != nil && sharedID==rack.debugSharedHallDestination(channel:1) && rack.debugSharedHallNodeCount==3,"Both strip sends must feed exactly one shared processor")
        var routing=StripAudioRouting();routing.mainOutput=false;routing.sharedHallSend=1
        var wet=original;wet.channelSettings.audioRouting=routing
        func energy(_ blocks:Int)throws->Double {
            var energy=0.0
            for _ in 0..<blocks {let out=try store.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(out.frameLength){let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);energy+=x*x}}}
            return energy
        }
        func pulse(_ channel:Int=0)throws->(Double,Double) {
            store.panic();_ = try energy(16)
            rack.noteOn(channel:channel,key:60,pitch:60,velocity:0.7,sourceID:100)
            let onset=try energy(4);_ = try energy(20)
            rack.panic(channel);_ = try energy(4);let tail=try energy(32)
            return (onset,tail)
        }
        let dry=try pulse();assert(dry.0>0.001)
        let token=store.beginAudition(0)!
        store.previewLayer(0,wet,token:token)
        assert(store.patch.layers[0]==original && store.playbackLayer(0).audioRouting==routing)
        let wetPreview=try pulse();assert(wetPreview.1>dry.1+0.00001,"Send-only routing must render a hall tail: dry \(dry), wet \(wetPreview)")
        store.endAudition(token)
        let discarded=try pulse();assert(abs(discarded.0/dry.0-1)<0.05)
        assert(rack.unit(channel:0)===unit && rack.graphGeneration==generation,"Routing controls must not reload the instrument or rebuild the graph")
        let confirm=store.beginAudition(0)!;store.previewLayer(0,wet,token:confirm);store.confirmAudition(confirm,index:0,layer:wet)
        assert(store.patch.layers[0].audioRouting==routing && store.patch.layers[1]==other)
        assert(store.saveSoundToLibrary(store.patch.layers[0],index:0))
        assert(store.librarySounds.last?.layer?.channelSettings.audioRouting==routing)
        let sourceSound=store.patch.layers[0].external
        store.sharedHallReturn=0;store.save()
        let silentReturn=try pulse();assert(silentReturn.0<1e-12 && silentReturn.1<1e-12)
        store.sharedHallReturn=1
        let wetAgain=try pulse();assert(wetAgain.1>0.00001)
        store.panic();_ = try energy(32);let cleared=try energy(32)
        assert(cleared<wetAgain.1*0.0001+1e-10,"Global Panic must clear the shared return, not leave an orphan tail: \(cleared)")
        // Both the send and main route are downstream of the performance fader.
        store.setGain(0,0);let muted=try pulse();assert(muted.0<1e-12 && muted.1<1e-12)
        store.setGain(0,0.4)
        var silent=wet;silent.channelSettings.audioRouting!.sharedHallSend=0;store.commitLayer(0,silent)
        let noRoute=try pulse();assert(noRoute.0<1e-12 && noRoute.1<1e-12)
        var otherWet=other;otherWet.channelSettings.audioRouting=routing
        store.commitLayer(1,otherWet)
        let independent=try pulse(1);assert(independent.1>0.00001)
        let stillSilent=try pulse(0)
        let isolatedRMS=sqrt((stillSilent.0+stillSilent.1)/Double(36*512*2))
        assert(isolatedRMS<0.00001,"The other strip's send must not enable this strip; allow only the measured native-AU reset floor: \(stillSilent), RMS \(isolatedRMS)")
        assert(rack.unit(channel:0)===unit && rack.graphGeneration==generation)
        store.commitLayer(1,other)
        store.commitLayer(0,wet)
        let before=rack.debugSharedHallDestination(channel:0),restorations=rack.samplerRestorationCount
        assert(store.audio.configure(3,other));try rack.remove(3)
        assert(rack.samplerRestorationCount>restorations && rack.debugSharedHallDestination(channel:0)==before && rack.debugSharedHallNodeCount==3)
        let restored=try pulse();assert(restored.1>0.00001)
        let accepted=store.patch.layers[0],acceptedUnit=rack.unit(channel:0),saved=try Data(contentsOf:root.appendingPathComponent("setlist.json"))
        var starts=0;rack.debugGraphFault={point in if case .restartEngine=point {starts+=1;if starts==1{return NSError(domain:"com.apple.coreaudio.avfaudio",code:-1)}};return nil}
        var replacement=TestFixtures.layer(1,gain:0.2);replacement.channelSettings.audioRouting=StripAudioRouting()
        store.commitLayer(0,replacement);rack.debugGraphFault=nil
        assert(starts==2 && store.patch.layers[0]==accepted && rack.unit(channel:0)===acceptedUnit && rack.debugSharedHallDestination(channel:0)==before)
        assert((try! Data(contentsOf:root.appendingPathComponent("setlist.json")))==saved)
        let afterFailure=try pulse();assert(afterFailure.1>0.00001 && store.patch.layers[0].external==sourceSound)
        store.setlist.patches[1].silencePrevious=true
        store.choose(1);assert(store.selected==1)
        // The master limiter/output path can retain an already-rendered block.
        let flushed=try energy(4),silenced=try energy(32)
        let residualRMS=sqrt(silenced/Double(32*512*2))
        // Native AU reset can leave a very small decay rather than bit-zero.
        // Require the post-flush residual below -100 dBFS RMS, not exact zero.
        assert(residualRMS<0.00001,"Silence Previous residual exceeds -100 dBFS RMS: \(residualRMS)")
        print("Silence Previous output-path flush energy: \(flushed); subsequent residual RMS: \(residualRMS)")
        store.choose(0)
        store.sharedHallReturn=0.6;store.save();store.stopAudio()
        let reopened=PerformanceStore();defer{reopened.stopAudio()}
        assert(reopened.patch.layers[0].audioRouting==routing && reopened.sharedHallReturn==0.6)
        try reopened.audio.prepareOffline();reopened.start();assert(reopened.started)
        let newRack=reopened.audio.externalRack!
        assert(newRack.debugSharedHallDestination(channel:0)==newRack.debugSharedHallDestination(channel:1) && newRack.debugSharedHallNodeCount==3)
        var invalid=StripAudioRouting();invalid.sharedHallSend = .nan
        var settings=ChannelSettings();settings.audioRouting=invalid;assert(!settings.validate())
        let encoded=try JSONEncoder().encode(ChannelSettings()),decoded=try JSONDecoder().decode(ChannelSettings.self,from:encoded)
        assert(decoded.audioRouting==nil && StripAudioRouting().mainOutput && StripAudioRouting().sharedHallSend==0)
        print("PASS strip routing: one shared wet hall, dry/send-only/no-route audio, independent preview/Confirm/Discard, post-fader send, shared return/global Panic, source identity, preset/save/reopen, topology restoration and rollback")
    }
}
