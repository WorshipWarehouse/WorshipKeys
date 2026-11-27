import Foundation

@main struct SamplerEnvelopeWorkflowTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        _ = TestFixtures.sound()
        let xml=Data("""
        <Ableton><AbletonDevicePreset><Device><MultiSampler><UserName Value="Arbitrary imported tone"/><VolumeAndPan><Envelope><AttackTime><Manual Value="1"/></AttackTime><DecayTime><Manual Value="1"/></DecayTime><SustainLevel><Manual Value="1"/></SustainLevel><ReleaseTime><Manual Value="20"/></ReleaseTime></Envelope></VolumeAndPan><Player><MultiSampleMap><SampleParts><MultiSamplePart><RootKey Value="60"/><SampleRef><FileRef><Name Value="Generated Fixture 0.wav"/></FileRef></SampleRef></MultiSamplePart></SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset></Ableton>
        """.utf8)
        let store=PerformanceStore(),rack=store.audio.externalRack!
        defer{store.stopAudio()}
        let report=try AbletonImport.inspect(xml,name:"Envelope workflow")
        let prepared=try await AbletonImport.prepare(report,sampleRoot:root,library:rack.libraryURL,archiveID:UUID().uuidString)
        var patch=try prepared.plan.assemble()
        var original=patch.layers[0];original.pan = -1;original.gain=0.4
        var other=original;other.id=UUID();other.pan=1;other.name="Independent instance"
        patch.layers[0]=original;patch.layers[1]=other
        store.setlist.patches.append(patch);store.choose(store.setlist.patches.count-1)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        assert(store.started && store.audio.running)
        let sound=original.external!,file=rack.libraryURL.appendingPathComponent(sound.fileName!)
        let source=try Data(contentsOf:file),wave=root.appendingPathComponent("Generated Fixture 0.wav"),waveHash=try AssetDigest.sha256(wave)
        let map=try StageKeysSampler.map(sound,library:rack.libraryURL)
        guard let base=map.editableEnvelope else{fatalError("Converted source must expose a representable envelope")}
        var slow=base;slow.attack=0.3;slow.lowVelocityAttack=0.3;slow.release=0.4
        var edited=original;edited.channelSettings.samplerEnvelopeOverride=slow
        let encoder=JSONEncoder(),decoder=JSONDecoder()
        let settings=try encoder.encode(ChannelSettings()),decoded=try decoder.decode(ChannelSettings.self,from:settings)
        assert(decoded.samplerEnvelopeOverride==nil)
        var legacy=store.setlist;legacy.version=6
        let upgraded=try decoder.decode(Setlist.self,from:encoder.encode(legacy)).upgraded()
        assert(upgraded.version==SetlistSchema.current && upgraded.patches.last!.layers[0].samplerEnvelope==nil)
        var invalid=edited;invalid.channelSettings.samplerEnvelopeOverride!.attack = .infinity
        assert(!invalid.channelSettings.validate())
        func onset(_ channel:Int)throws->Double {
            store.panic();for _ in 0..<40 {_ = try store.audio.offlineBlock()}
            rack.noteOn(channel:channel,key:60,pitch:60,velocity:0.7,sourceID:Int32(100+channel))
            var energy=0.0
            for _ in 0..<8 {let out=try store.audio.offlineBlock();for i in 0..<Int(out.frameLength){let x=Double(out.floatChannelData![channel][i]);assert(x.isFinite);energy+=x*x}}
            rack.noteOff(channel:channel,key:60);return energy
        }
        let fast=try onset(0),untouched=try onset(1)
        assert(fast>0.001 && untouched>0.001)
        let token=store.beginAudition(0)!
        store.previewLayer(0,edited,token:token)
        assert(store.patch.layers[0]==original && store.playbackLayer(0).samplerEnvelope==slow)
        let preview=try onset(0);assert(preview<fast*0.4,"Envelope preview must change actual strip onset: \(preview), \(fast)")
        let otherAfter=try onset(1);assert(abs(otherAfter/untouched-1)<0.05 && store.patch.layers[1]==other)
        store.endAudition(token)
        assert(store.patch.layers[0]==original && store.playbackLayer(0).samplerEnvelope==nil)
        let discarded=try onset(0);assert(abs(discarded/fast-1)<0.05,"Discard restores the original audible envelope")
        let stale=store.beginAudition(0)!,current=store.beginAudition(0)!
        store.previewLayer(0,edited,token:stale);store.confirmAudition(stale,index:0,layer:edited)
        assert(store.patch.layers[0]==original && store.playbackLayer(0).samplerEnvelope==nil)
        store.previewLayer(0,edited,token:current);store.confirmAudition(current,index:0,layer:edited)
        assert(store.patch.layers[0].samplerEnvelope==slow && store.patch.layers[1]==other)
        let committed=try onset(0);assert(committed<fast*0.4)
        store.save();assert(store.saveSoundToLibrary(store.patch.layers[0],index:0))
        assert(store.librarySounds.last?.layer?.channelSettings.samplerEnvelopeOverride==slow)
        let reopened=PerformanceStore();defer{reopened.stopAudio()}
        assert(reopened.patch.layers[0].samplerEnvelope==slow && reopened.patch.layers[1]==other)
        // The same envelope must be applied when sample branches are rebuilt.
        let branches=[ImportedBranch(name:"Envelope branch",sampleLayers:[0],rack:ImportedRack())]
        try rack.configureParallel(channel:0,branches:branches,tempo:120)
        let branched=try onset(0);assert(branched<fast*0.4 && branched>0)
        try rack.configureParallel(channel:0,branches:nil,tempo:120)
        let before=rack.samplerRestorationCount
        assert(store.audio.configure(2,other));try rack.remove(2)
        assert(rack.samplerRestorationCount>before)
        let restored=try onset(0);assert(restored<fast*0.4 && restored>0)
        // Reject a graph failure without publishing or saving the new envelope.
        let accepted=store.patch.layers[0],unit=rack.unit(channel:0),otherUnit=rack.unit(channel:1)
        let saved=try Data(contentsOf:root.appendingPathComponent("setlist.json"))
        var starts=0;rack.debugGraphFault={point in if case .restartEngine=point {starts+=1;if starts==1{return NSError(domain:"com.apple.coreaudio.avfaudio",code:-1)}};return nil}
        var rejected=accepted;rejected.channelSettings.samplerEnvelopeOverride!.attack=0.5
        store.commitLayer(0,rejected);rack.debugGraphFault=nil
        assert(starts==2 && store.patch.layers[0]==accepted && rack.unit(channel:0)===unit && rack.unit(channel:1)===otherUnit)
        assert((try! Data(contentsOf:root.appendingPathComponent("setlist.json")))==saved)
        // Removing the override restores the authored envelope, with the same definition.
        var reset=accepted;reset.channelSettings.samplerEnvelopeOverride=nil;store.commitLayer(0,reset)
        assert(store.patch.layers[0].samplerEnvelope==nil && store.patch.layers[0].external==sound)
        let resetOnset=try onset(0);assert(abs(resetOnset/fast-1)<0.05)
        assert((try! Data(contentsOf:file))==source && (try! AssetDigest.sha256(wave))==waveHash)
        // A rejected nonfinite edit preserves the session and held note ownership.
        let retained=store.patch.layers[0],retainedUnit=rack.unit(channel:0)
        store.noteOn(60);assert(store.held.contains(60))
        store.commitLayer(0,invalid)
        assert(store.patch.layers[0]==retained && rack.unit(channel:0)===retainedUnit && store.held.contains(60))
        store.panic();store.stopAudio()
        // Start the reopened document and verify its saved envelope is audible.
        try reopened.audio.prepareOffline();reopened.master=0.1;reopened.reverb=0;reopened.start()
        assert(reopened.started && reopened.audio.running)
        for _ in 0..<40 {_ = try reopened.audio.offlineBlock()}
        reopened.audio.externalRack!.noteOn(channel:0,key:60,pitch:60,velocity:0.7,sourceID:100)
        var reopenedEnergy=0.0
        for _ in 0..<8 {let out=try reopened.audio.offlineBlock();for i in 0..<Int(out.frameLength){let x=Double(out.floatChannelData![0][i]);assert(x.isFinite);reopenedEnergy+=x*x}}
        assert(reopenedEnergy>0 && reopenedEnergy<fast*0.4,"Saved override must change onset after reopening")
        reopened.panic()
        print("PASS strip envelope workflow: real preview/confirm/discard/reset audio, independent shared source instances, stale tokens, save/reopen/reusable preset, parallel rebuild, graph restoration/failure rollback and unchanged source bytes")
    }
}
