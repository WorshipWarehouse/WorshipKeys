import Foundation

@main struct NordEffectMappingTests {
    @MainActor static func main()async throws {
        func morph(_ value:String)->[String:String] {["value":value]}
        let chorus:[String:Any]=["on":true,"mode":"CHOR","rate":morph("1.5"),"amount":morph("4.0"),"masterClock":false]
        let tremolo:[String:Any]=["on":false,"mode":"TREM","rate":morph("2.0 Hz"),"amount":morph("7.0"),"masterClock":false]
        let delay:[String:Any]=["on":true,"masterClock":false,"tempo":morph("250 ms (120 x2 bpm)"),"mix":morph("3.0"),"feedback":morph("4.0"),"pingPong":true]
        let eq:[String:Any]=["on":true,"mode":"off","bass":"+3.0 dB","mid":"-2.0 dB","treb":"+1.0 dB","freq":morph("1500 Hz")]
        let reverb:[String:Any]=["on":true,"type":"HALL","amount":morph("2.0")]
        let c=NordProgram.correlate("fxMod2",chorus)!.effect
        assert(c.kind==5 && c.values[0]==1.5 && c.values[1]==0.4 && c.values[2]==0 && c.validate())
        assert(!NordProgram.correlate("fxMod1",tremolo)!.effect.enabled)
        let d=NordProgram.correlate("delay",delay)!.effect
        assert(d.playbackDelay!.left==0.25 && !d.playbackDelay!.leftSynced && d.playbackDelay!.pingPong && d.values[0]==0.4 && d.values[3]==0.3)
        let q=NordProgram.correlate("ampSimEq",eq)!.effect
        assert(q.values[4]==3 && q.values[12]==1500 && q.values[13] == -2 && q.values[19]==1)
        let r=NordProgram.correlate("reverb",reverb)!.effect
        assert(r.stageReverbMode == .hall && r.values[7]==0.8 && r.values[8]==0.2)
        var invalid=delay;invalid["feedback"]=morph("10.0")
        assert(NordProgram.correlate("delay",invalid)==nil,"Never silently clip source feedback to native limits")
        invalid=chorus;invalid["masterClock"]=true;assert(NordProgram.correlate("fxMod2",invalid)==nil)
        invalid=chorus;invalid["rate"]=morph("nan");assert(NordProgram.correlate("fxMod2",invalid)==nil)
        invalid=eq;invalid["mode"]="Unknown amp";assert(NordProgram.correlate("ampSimEq",invalid)==nil)
        assert(NordProgram.correlate("comp",["on":true,"amount":"5.0","response":"fast"])==nil)
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        var raw=Data("CBIN".utf8);raw.append(Data(repeating:0,count:60))
        let section:[String:Any]=["id":"A","kind":"piano","enabled":true,"enabledSceneII":true,"volume":morph("0.0 dB"),"kbZones":"1111","sustainPedal":true,"octaveShift":0,"fxMod1":tremolo,"fxMod2":chorus,"ampSimEq":eq,"delay":delay,"reverb":reverb]
        let envelope:[String:Any]=["schema":NordProgram.schema,"model":"ns4","decoder":["repository":"WorshipWarehouse/opennord","revision":String(repeating:"a",count:40),"license":"AGPL-3.0-or-later"],"source":["bytes":raw.base64EncodedString(),"sha256":AssetDigest.sha256(raw)],"program":["parsed":true,"kind":"program","name":"Generated Nord FX","layers":[section],"organFx":["mod2":chorus]],"parameters":[[String:Any]]()]
        let bytes=try JSONSerialization.data(withJSONObject:envelope,options:[.sortedKeys]),archive=UUID().uuidString
        let preview=try NordProgram.preview(bytes,archiveID:archive)
        let source=preview.plan.document.sources[0],processors=source.components!.filter{$0.effect != nil}
        assert(processors.count==5 && processors.allSatisfy{$0.destination == .sourceArchive && $0.classification == .approximated})
        assert(preview.plan.preparedLayers[source.id]!.effects.allSatisfy{$0.kind==0},"Proposals do not activate without selection")
        let ids=Set(processors.filter{["fxMod2","ampSimEq","delay","reverb"].contains($0.name)}.map(\.id))
        let selected=try NordProgram.preview(bytes,archiveID:archive,effects:[source.id:ids])
        let state=selected.plan.preparedLayers[source.id]!
        assert(state.effects.map(\.kind)==[5,3,13] && state.channelSettings.equalizer[4].frequency==1500 && state.channelSettings.equalizer[1].gain==3)
        assert(selected.plan.document.sources[1].components!.allSatisfy{$0.scope == .sharedBus && $0.destination == .sourceArchive},"Shared organ effects remain inactive and never become per-strip substitutes")
        let sharedChorus=selected.plan.document.sources[1].components!.first{$0.kind == .processor}!
        assert(sharedChorus.name=="mod2" && sharedChorus.effect==c && sharedChorus.sourceEffectIndex==1)
        let rotor:[String:Any]=["on":true,"drive":"2.9","stop":false,"fast":true,"stopPosition":"front","vibChorusType":"B3 C1"]
        let nativeRotor=NordProgram.correlate("rotary",rotor)!.effect
        assert(nativeRotor.kind==14 && nativeRotor.values[0]==2 && abs(nativeRotor.values[4]-0.29)<0.000001)
        var slow=rotor;slow["fast"]=false;assert(NordProgram.correlate("rotary",slow)!.effect.values[0]==1)
        var stopped=rotor;stopped["stop"]=true;assert(NordProgram.correlate("rotary",stopped)!.effect.values[0]==0)
        var rotorOff=rotor;rotorOff["on"]=false;assert(!NordProgram.correlate("rotary",rotorOff)!.effect.enabled)
        for bad in ["11.0","nan","-1.0"] {var value=rotor;value["drive"]=bad;assert(NordProgram.correlate("rotary",value)==nil)}
        for missing in ["fast","stop","drive"] {var value=rotor;value.removeValue(forKey:missing);assert(NordProgram.correlate("rotary",value)==nil)}
        var sharedEnvelope=envelope,sharedProgram=envelope["program"] as! [String:Any]
        let organA:[String:Any]=["id":"A","kind":"organ","enabled":true,"enabledSceneII":true,"volume":morph("0.0 dB"),"kbZones":"1111","sustainPedal":true,"octaveShift":0]
        var organB=organA;organB["id"]="B"
        sharedProgram["layers"]=[section,organA,organB]
        sharedProgram["organFx"]=["mod1":tremolo,"mod2":chorus,"ampSimEq":eq,"comp":["on":true,"amount":"5.0","response":"fast"],"delay":delay,"reverb":reverb,"rotary":rotor]
        sharedEnvelope["program"]=sharedProgram
        let sharedBytes=try JSONSerialization.data(withJSONObject:sharedEnvelope,options:[.sortedKeys])
        let shared=try NordProgram.preview(sharedBytes,archiveID:archive)
        let bus=shared.plan.document.sources.first{$0.name=="Organ shared effects"}!,rotaryBus=shared.plan.document.sources.first{$0.name=="Shared rotary"}!
        let busProcessors=bus.components!.filter{$0.kind == .processor}
        assert(busProcessors.map(\.name)==["mod1","mod2","ampSimEq","comp","delay","reverb"] && busProcessors.map{$0.sourceEffectIndex!}==Array(0..<6))
        assert(busProcessors.map{$0.effect?.kind}==[2,5,7,nil,3,13] && busProcessors[3].classification == .unsupported)
        assert(bus.components!.first!.kind == .routing && bus.components!.first!.effect==nil,"A chain grouping is not a single processor instance")
        assert(busProcessors.allSatisfy{$0.scope == .sharedBus && $0.destination == .sourceArchive} && bus.upstreamSourceIDs!.count==2)
        assert(busProcessors[1].parameters["Native Frequency"]=="1.5 Hz" && busProcessors[1].parameters["Native Depth"]=="0.4 fraction")
        assert(rotaryBus.components![0].effect==nativeRotor && rotaryBus.components![0].parameters["Native Slow Rate"]=="44 rpm")
        assert(shared.plan.preparedLayers.values.allSatisfy{$0.effects.allSatisfy{$0.kind==0}},"Native bus proposals never silently activate or duplicate onto source strips")
        do {_ = try NordProgram.preview(sharedBytes,archiveID:archive,effects:[bus.id:Set(busProcessors.map(\.id))]);fatalError("Shared processors admitted as strip selections")}catch{}
        let repeatShared=try NordProgram.preview(sharedBytes,archiveID:archive)
        assert(repeatShared.plan.document==shared.plan.document,"Processor IDs and native parameter proposals remain stable")
        let sharedPatch=try shared.plan.assemble(),sharedDecoded=try JSONDecoder().decode(Patch.self,from:JSONEncoder().encode(sharedPatch))
        assert(sharedDecoded.deconstruction==sharedPatch.deconstruction)
        print("PASS shared source FX: six independent organ processor records, stable IDs/order, scoped native proposals, unknown compressor retention, rotor saved-state controls, native defaults, no hidden activation and exact report round trip")
        let overflow = try NordProgram.preview(bytes, archiveID: archive, effects: [source.id: Set(processors.map(\.id))])
        assert(overflow.plan.preparedLayers[source.id]?.importedRack?.effects.map(\.kind) == [13])
        assert(overflow.plan.document.sources[0].components!.contains { $0.name == "reverb" && $0.destination == .rackEffect(0) })
        let store=PerformanceStore()
        let file=root.appendingPathComponent("Effects.uwknord");try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);try bytes.write(to:file)
        let instrument=try TestFixtures.exs(in:root.appendingPathComponent("Generated FX instrument"))
        assert(store.importLibrarySound(instrument,sampleRoot:instrument.deletingLastPathComponent()) != nil)
        store.inspectNordProgram(file)
        store.setNordProgramReplacement(source.id,store.librarySounds.last!.id)
        for id in ids {store.selectNordProgramEffect(source.id,id,true)}
        assert(store.nordProgramEffects[source.id]==ids)
        let accepted=store.nordProgramPreview!.plan
        let fourth=processors.first{$0.name=="fxMod1"}!.id
        store.selectNordProgramEffect(source.id,fourth,true)
        assert(store.nordProgramEffects[source.id] == ids.union([fourth]))
        assert(store.nordProgramPreview!.plan.preparedLayers[source.id]?.importedRack?.effects.map(\.kind) == [13])
        store.selectNordProgramEffect(source.id, fourth, false)
        assert(store.nordProgramEffects[source.id] == ids && store.nordProgramPreview!.plan.document == accepted.document)
        let beforeHall=store.nordProgramPreview!.plan
        let busID=beforeHall.document.reviewableSharedBuses[0].id
        store.reviewImportedSharedHall(source:.nord,sourceBusID:busID,sends:[source.id:0.6],acknowledged:false)
        assert(store.nordProgramPreview!.plan.document==beforeHall.document,"Unacknowledged review cannot change the plan")
        store.reviewImportedSharedHall(source:.nord,sourceBusID:busID,sends:[source.id:0.6],acknowledged:true)
        let reviewedHall=store.nordProgramPreview!.plan
        assert(reviewedHall.document.reviewedSharedHall?.sourceBusID==busID && reviewedHall.preparedLayers[source.id]!.audioRouting.sharedHallSend==0.6)
        assert(reviewedHall.document.sources==beforeHall.document.sources,"Retain Nord shared organ effects in their original scope")
        store.setNordProgramReplacement(source.id,nil)
        store.selectNordProgramEffect(source.id,ids.first!,false)
        assert(store.nordProgramPreview!.plan.document==reviewedHall.document && store.nordProgramPreview!.plan.preparedLayers==reviewedHall.preparedLayers,"Instrument/FX edits cannot silently discard reviewed shared routing")
        store.removeImportedSharedHallReview(source:.nord)
        assert(store.nordProgramPreview!.plan.document==beforeHall.document && store.nordProgramPreview!.plan.preparedLayers==beforeHall.preparedLayers)
        store.reviewImportedSharedHall(source:.nord,sourceBusID:busID,sends:[source.id:0.6],acknowledged:true)
        store.assembleNordProgram()
        assert(store.patch.layers[0].effects.map(\.kind)==[5,3,13])
        assert(store.patch.deconstruction?.reviewedSharedHall==reviewedHall.document.reviewedSharedHall && store.patch.layers[0].audioRouting.sharedHallSend==0.6,"Fresh source/library revalidation must admit the explicit binding")
        let retained=root.appendingPathComponent("Nord Program Sources/"+reviewedHall.document.sourceArchiveID)
        assert((try? Data(contentsOf:retained.appendingPathComponent("program.ns4p")))==raw)
        assert((try? Data(contentsOf:retained.appendingPathComponent("program.uwknord")))==bytes)
        store.save()
        let saved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(saved.patches.last!.layers==store.patch.layers && saved.patches.last!.deconstruction==store.patch.deconstruction)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        assert(store.audio.externalRack!.debugSharedHallNodeCount==3 && store.audio.externalRack!.debugSharedHallDestination(channel:0) != nil)
        store.noteOn(60,velocity:0.8)
        var energy=0.0
        for _ in 0..<60 {let buffer=try store.audio.offlineBlock();for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {let x=Double(buffer.floatChannelData![channel][frame]);assert(x.isFinite);energy+=x*x}}}
        assert(energy>0.001,"Explicit correlated processors must render through the real sampler/effect chain")
        // A fully wet absolute delay must withhold the dry attack. This checks
        // that the mapped timing reaches real processing, not just JSON values.
        var fullWetSource=delay;fullWetSource["mix"]=morph("10.0");fullWetSource["feedback"]=morph("0.0");fullWetSource["pingPong"]=false
        let fullWet=NordProgram.correlate("delay",fullWetSource)!.effect
        var isolated=store.patch.layers[0];isolated.effects=[fullWet,AudioEffect(),AudioEffect()];isolated.channelSettings.eqEnabled=false
        // Keep the existing delay timing measurement isolated from the newly tested hall tail.
        isolated.channelSettings.audioRouting=StripAudioRouting();store.sharedHallReturn=0
        store.panic();store.commitLayer(0,isolated)
        for _ in 0..<8 {_ = try store.audio.offlineBlock()}
        store.noteOn(60,velocity:0.8)
        var early=0.0,late=0.0
        for block in 0..<60 {let buffer=try store.audio.offlineBlock();for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {
            let x=Double(buffer.floatChannelData![channel][frame]);assert(x.isFinite)
            if block<12 {early+=x*x};if block>=30 {late+=x*x}
        }}}
        assert(late>0.001 && early<late*0.000001,"Mapped 250 ms fully wet delay must suppress the early dry attack and render later audio")
        // Check that the proposed saved rotary controls reach the actual native
        // processor in isolation. This does not qualify shared source-graph execution.
        store.panic()
        var rotorProbe=store.patch.layers[0];rotorProbe.effects=[nativeRotor,AudioEffect(),AudioEffect()]
        rotorProbe.channelSettings.audioRouting=StripAudioRouting();rotorProbe.channelSettings.eqEnabled=false
        store.commitLayer(0,rotorProbe);store.noteOn(60,velocity:0.8)
        var rotorEnergy=0.0
        for _ in 0..<60 {let buffer=try store.audio.offlineBlock();for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {let x=Double(buffer.floatChannelData![channel][frame]);assert(x.isFinite);rotorEnergy+=x*x}}}
        assert(rotorEnergy>0.001 && store.patch.layers[0].effects[0]==nativeRotor,"Correlated rotary proposal must render through the native processor with its saved controls")
        store.panic();store.stopAudio()
        print("PASS Nord FX: explicit unit/control correlations, bypass, refusal without clipping, opt-in slots/EQ, shared-scope isolation, excess-selection rollback, persistence and real processed audio")
    }
}
