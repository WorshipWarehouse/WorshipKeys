import Foundation

@main struct NordProgramTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let archive=UUID().uuidString
        // Synthetic decoded-envelope contract fixture, not a binary Nord parser fixture.
        var raw=Data("CBIN".utf8);raw.append(Data(repeating:0,count:60))
        var parameters:[[String:Any]]=[["group":"m","baseName":"split on/off","display":"on"]]
        for (pair,note) in [("1-2","F2"),("2-3","C4"),("3-4","F5")] {
            let name="KB zones "+pair+" split point"
            parameters += [["group":"m","baseName":name+" on/off","display":"on"],["group":"m","baseName":name,"display":note],["group":"m","baseName":name+" Xfade","display":"none"]]
        }
        let common:[String:Any]=["id":"A","enabled":true,"enabledSceneII":true,"octaveShift":0,"sustainPedal":true]
        var piano=common;piano["kind"]="piano";piano["volume"]=["value":"-6.0 dB","wheel":"+2.0 dB"];piano["kbZones"]="11oo";piano["pianoModelId"]=123;piano["pianoModelName"]="Synthetic dependency"
        piano["reverb"]=["on":true,"amount":["value":"3.0"],"type":"HALL"]
        var synth=common;synth["kind"]="synth";synth["volume"]=["value":"-12.0 dB"];synth["kbZones"]="oo11";synth["source"]="samples";synth["sample"]=["id":456,"name":"Generated sample dependency"]
        var organ=common;organ["kind"]="organ";organ["volume"]=["value":"0.0 dB"];organ["kbZones"]="1111";organ["enabledSceneII"]=false
        let envelope:[String:Any]=["schema":NordProgram.schema,"model":"ns4","decoder":["repository":"WorshipWarehouse/opennord","revision":String(repeating:"a",count:40),"license":"AGPL-3.0-or-later"],"source":["bytes":raw.base64EncodedString(),"sha256":AssetDigest.sha256(raw),"fileName":"Synthetic.ns4p"],"program":["parsed":true,"kind":"program","name":"Generated Nord Setup","activeScene":"II","layers":[piano,synth,organ],"organFx":["rotary":["on":true,"fast":false]],"warnings":[String]()],"parameters":parameters]
        func encoded(_ value:[String:Any])throws->Data {try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])}
        let bytes=try encoded(envelope)
        let preview=try NordProgram.preview(bytes,archiveID:archive),plan=preview.plan
        assert(plan.document.valid && plan.document.sources.count==4 && plan.document.definitions.isEmpty)
        var preset = envelope
        preset["source"] = ["bytes": raw.base64EncodedString(), "sha256": AssetDigest.sha256(raw), "fileName": "Synthetic.ns4n"]
        piano["kbZones"] = "1111"
        preset["program"] = ["parsed": true, "kind": "preset", "name": "Generated Nord Preset", "layers": [piano]]
        preset["parameters"] = []
        let presetPreview = try NordProgram.preview(encoded(preset), archiveID: UUID().uuidString)
        let presetArchive = root.appendingPathComponent("Preset Archive")
        try NordProgram.retain(presetPreview, to: presetArchive)
        let retainedPreset = try Data(contentsOf: presetArchive.appendingPathComponent("preset.ns4n"))
        assert(retainedPreset == raw)
        piano["kbZones"] = "11oo"
        let sources=plan.document.sources.filter{$0.role == .instrument}
        assert(sources.map(\.name)==["Synthetic dependency","Generated sample dependency","Synthetic"])
        assert(Set(sources.map(\.id)).count==3,"Section IDs include engine, not just A/B/C letter")
        assert(sources[0].stripState!.low==0 && sources[0].stripState!.high==59)
        assert(sources[1].stripState!.low==60 && sources[1].stripState!.high==127)
        assert(abs(sources[0].stripState!.gain-0.501187)<0.00001 && abs(sources[1].stripState!.gain-0.251189)<0.00001)
        assert(sources[2].stripState!.muted,"Saved scene II controls activation independently")
        assert(sources[0].components!.contains{$0.name=="reverb" && $0.scope == .strip && $0.destination == .sourceArchive})
        assert(plan.document.sources.last!.components!.allSatisfy{$0.scope == .sharedBus && $0.destination == .sourceArchive})
        assert(plan.document.version==4 && plan.document.sources.last!.upstreamSourceIDs==[sources[2].id],"A decoded rotary-only record retains the organ input without inventing an earlier effects chain")
        var routedPiano=piano;routedPiano["ampSimEq"]=["on":true,"mode":"TO ROTARY"]
        var bypassedSynth=synth;bypassedSynth["ampSimEq"]=["on":false,"mode":"TO ROTARY"]
        var organB=organ;organB["id"]="B"
        var routedProgram=envelope["program"] as! [String:Any]
        routedProgram["layers"]=[routedPiano,bypassedSynth,organ,organB]
        routedProgram["organFx"]=["mod2":["on":true,"mode":"CHOR"],"rotary":["on":true,"fast":false]]
        var routedEnvelope=envelope;routedEnvelope["program"]=routedProgram
        let routedBytes=try encoded(routedEnvelope),routed=try NordProgram.preview(routedBytes,archiveID:archive)
        let routedSources=routed.plan.document.sources,chain=routedSources.first{$0.name=="Organ shared effects"}!,rotary=routedSources.first{$0.name=="Shared rotary"}!
        assert(chain.upstreamSourceIDs==[routedSources[2].id,routedSources[3].id],"Both organ sections, including inactive scene inputs, retain one shared chain")
        assert(rotary.upstreamSourceIDs==[chain.id,routedSources[0].id] && !rotary.upstreamSourceIDs!.contains(routedSources[1].id),"Only an enabled To Rotary amp assignment creates the direct piano/synth relationship")
        assert(chain.components![0].parameters["rotary.on"]==nil && rotary.components![0].parameters["on"]=="true","Rotary parameters belong to their separate shared stage")
        assert(routedSources.filter{$0.role == .sharedBus}.allSatisfy{$0.components!.allSatisfy{$0.destination == .sourceArchive && $0.effect==nil}})
        let routedPatch=try routed.plan.assemble(including:[routedSources[0].id])
        assert(routedPatch.deconstruction!.sources.first{$0.id==chain.id}!.upstreamSourceIDs==chain.upstreamSourceIDs,"Omitting instruments retains original topology rather than rewriting the source graph")
        let reopenedRouted=try JSONDecoder().decode(Patch.self,from:JSONEncoder().encode(routedPatch))
        assert(reopenedRouted.deconstruction==routedPatch.deconstruction)
        let repeatRouted=try NordProgram.preview(routedBytes,archiveID:archive)
        assert(repeatRouted.plan.document==routed.plan.document)
        let placeholder=try plan.assemble()
        assert(placeholder.layers.prefix(3).allSatisfy{!$0.loaded && $0.instrument == -1})
        assert(placeholder.layers[0].gain==sources[0].stripState!.gain,"Silent descriptors retain base levels without a fallback engine")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let automaticFile = root.appendingPathComponent("Automatic.uwknord")
        try bytes.write(to: automaticFile)
        setenv("STAGEKEYS_DATA_DIR", root.appendingPathComponent("automatic-nord").path, 1)
        let automatic = PerformanceStore()
        let prior = automatic.patch.id
        let count = automatic.setlist.patches.count
        automatic.inspectNordProgram(automaticFile,automaticEffects:true,createPatch:true)
        let scenes = Array(automatic.setlist.patches.dropFirst(count))
        assert(scenes.count == 2, automatic.message ?? "Automatic Nord import did not add both distinct scenes")
        assert(automatic.patch.id == prior && automatic.message == nil)
        assert(scenes.map(\.name) == ["Generated Nord Setup · Scene II", "Generated Nord Setup · Scene I"])
        assert(scenes[0].layers[2].muted && !scenes[1].layers[2].muted)
        assert(scenes.allSatisfy { $0.layers[0].effects.contains { $0.kind == 13 && $0.enabled } })
        assert(scenes.allSatisfy { $0.layers.allSatisfy { !$0.loaded } })
        assert(scenes[0].deconstruction?.sourceArchiveID == scenes[1].deconstruction?.sourceArchiveID)
        let embedded = ["Generated_Grand_XL_6.1.npno": "installed-piano"]
        assert(NordProgram.matchBundleAsset(reference: "Nord piano model 123 · Generated Grand XL", installed: embedded) == "installed-piano")
        assert(NordProgram.matchBundleAsset(reference: "Nord piano model 123 · Generated Grand XL 6.2", installed: embedded) == nil)
        assert(NordProgram.matchBundleAsset(reference: "Nord piano model 123 · Generated Grand XL", installed: embedded.merging(["Generated Grand XL 6.2.npno": "other"]) { $1 }) == nil)
        var downloadEnvelope = envelope
        downloadEnvelope["factoryDependencies"] = [
            ["name": "Generated Exact 6.1", "filename": "Generated_Exact_6.1.npno"],
            ["name": "Generated Exact 6.1", "filename": "Unrelated.npno"],
            ["name": "Other", "filename": "../Other.nsmp4"]
        ]
        let hints = try NordProgram.factoryDependencies(in: encoded(downloadEnvelope))
        assert(hints.map(\.filename) == ["Generated_Exact_6.1.npno"])
        setenv("STAGEKEYS_DATA_DIR", root.path, 1)
        let repeatPlan=try NordProgram.preview(bytes,archiveID:archive).plan
        assert(repeatPlan.document==plan.document && repeatPlan.preparedLayers==plan.preparedLayers)
        var invalid=envelope
        invalid["source"]=["bytes":raw.base64EncodedString(),"sha256":String(repeating:"0",count:64)]
        do {_ = try NordProgram.preview(encoded(invalid),archiveID:archive);fatalError("Changed source hash admitted")}catch{}
        invalid=envelope
        var badProgram=envelope["program"] as! [String:Any];badProgram["layers"]=[piano,piano];invalid["program"]=badProgram
        do {_ = try NordProgram.preview(encoded(invalid),archiveID:archive);fatalError("Duplicate sections admitted")}catch{}
        var richPiano=piano
        richPiano["extraMorphMetadata"]=Dictionary(uniqueKeysWithValues:(0..<150).map{("field\($0)","value\($0)")})
        var richProgram=envelope["program"] as! [String:Any];richProgram["layers"]=[richPiano,synth,organ]
        var richEnvelope=envelope;richEnvelope["program"]=richProgram
        let rich=try NordProgram.preview(encoded(richEnvelope),archiveID:archive)
        let richParameters=rich.plan.document.sources[0].components!.first{$0.kind == .sourceParameters}!.parameters
        assert(richParameters.count==128 && richParameters["Additional retained parameters"] != nil,"Bounded UI previews must explicitly identify additional archived fields")
        let output=root.appendingPathComponent("Retained",isDirectory:true)
        try NordProgram.retain(preview,to:output)
        assert((try! Data(contentsOf:output.appendingPathComponent("program.ns4p")))==raw)
        assert((try! Data(contentsOf:output.appendingPathComponent("program.uwknord")))==bytes)
        do {try NordProgram.retain(preview,to:output);fatalError("Existing archive overwritten")}catch{}

        let store=PerformanceStore()
        let instrument=try TestFixtures.exs(in:root.appendingPathComponent("Generated instrument"))
        guard store.importLibrarySound(instrument,sampleRoot:instrument.deletingLastPathComponent()) != nil,
              let entry=store.librarySounds.last,entry.sound != nil else{fatalError(store.message ?? "Generated instrument conversion failed")}
        let file=root.appendingPathComponent("Generated.uwknord");try bytes.write(to:file)
        store.inspectNordProgram(file)
        assert(store.nordProgramPreview != nil,store.message ?? "No Nord preview")
        store.setNordProgramReplacement(sources[0].id,entry.id)
        store.setNordProgramReplacement(sources[1].id,entry.id)
        let replacementPlan=store.nordProgramPreview!.plan
        assert(replacementPlan.document.definitions.count==1,"Shared reusable definition; separate performance instances")
        assert(replacementPlan.document.sources.prefix(2).allSatisfy{$0.status == .translated && $0.components!.first{$0.kind == .instrument}!.classification == .approximated})
        // Disjoint masks/crossfades may be retained as descriptors but cannot
        // silently become full-range replacement playback.
        var disjointPiano=piano;disjointPiano["kbZones"]="1o1o"
        var disjointProgram=envelope["program"] as! [String:Any];disjointProgram["layers"]=[disjointPiano,synth,organ]
        invalid=envelope;invalid["program"]=disjointProgram
        let disjoint=try NordProgram.preview(encoded(invalid),archiveID:archive)
        assert(disjoint.plan.document.sources[0].findings.contains{$0.contains("Disjoint")})
        do {_ = try NordProgram.preview(encoded(invalid),archiveID:archive,replacements:[sources[0].id:entry.id],entries:store.librarySounds);fatalError("Disjoint replacement admitted")}catch{}
        store.assembleNordProgram()
        assert(store.patch.deconstruction?.format=="Nord Stage 4 / OpenNord",store.message ?? "No imported patch")
        assert(store.patch.layers.prefix(2).allSatisfy(\.loaded) && !store.patch.layers[2].loaded)
        assert(store.patch.layers.prefix(3).allSatisfy{$0.effects.allSatisfy{$0.kind==0}},"Archived Nord processing is not duplicated or guessed")
        assert(store.patch.layers[0].low==0 && store.patch.layers[1].low==60)
        let originalSecond=store.patch.layers[1]
        store.setGain(0,0.15)
        assert(store.patch.layers[1]==originalSecond)
        let firstID=store.patch.layers[0].id
        store.reorderLayer(0,1)
        assert(store.patch.deconstruction!.sources[0].destinationLayerID==firstID && store.patch.layers[1].id==firstID)
        assert(store.saveSoundToLibrary(store.patch.layers[1],index:1))
        store.save()
        let reopened=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(reopened.patches.last!.layers==store.patch.layers && reopened.patches.last!.deconstruction==store.patch.deconstruction)
        let retained=root.appendingPathComponent("Nord Program Sources/"+store.patch.deconstruction!.sourceArchiveID)
        assert((try! Data(contentsOf:retained.appendingPathComponent("program.ns4p")))==raw)
        try store.audio.prepareOffline();store.audio.master(0.1)
        for index in 0..<2 {
            store.audio.panic()
            assert(store.audio.configure(index,store.patch.layers[index]))
            store.audio.gain(0,index==0 ? 0.3:0,seconds:0);store.audio.gain(1,index==1 ? 0.3:0,seconds:0)
            store.audio.noteOn(key:60,pitch:60,instrument:-1,layer:index,velocity:0.8)
            var energy=0.0
            for _ in 0..<40 {let buffer=try store.audio.offlineBlock();for frame in 0..<Int(buffer.frameLength){let x=Double(buffer.floatChannelData![0][frame]);assert(x.isFinite);energy+=x*x}}
            assert(energy>0.001,"Explicit replacement must play through the actual audio engine")
        }
        store.reverb=0;store.master=0.1;store.start()
        assert(store.started && store.audio.offline,"Store must be running in offline mode before exercising its MIDI entry point")
        var upper=store.patch.layers[0];upper.pan=1;store.commitLayer(0,upper)
        var lower=store.patch.layers[1];lower.pan = -1;store.commitLayer(1,lower)
        func splitEnergy(_ note:Int)throws->(Double,Double) {
            store.panic();store.noteOn(note,velocity:0.8)
            for _ in 0..<4 {_ = try store.audio.offlineBlock()} // Existing gain/mixer settling.
            var energy=[0.0,0.0]
            for _ in 0..<24 {let buffer=try store.audio.offlineBlock();for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {
                let x=Double(buffer.floatChannelData![channel][frame]);assert(x.isFinite);energy[channel]+=x*x
            }}}
            store.noteOff(note);return (energy[0],energy[1])
        }
        let below=try splitEnergy(59),atBoundary=try splitEnergy(60)
        assert(below.0>0.001 && below.1<below.0*0.0001,"The lower Nord replacement alone must receive the note below C4")
        assert(atBoundary.1>0.001 && atBoundary.0<atBoundary.1*0.0001,"The upper Nord replacement alone must receive C4")
        store.panic();store.stopAudio()
        // Optional on-demand real-decoder envelope; default fixtures never need a fork.
        if let path=ProcessInfo.processInfo.environment["UWK_OPENNORD_TEST_ENVELOPE"] {
            let actual=try NordProgram.preview(Data(contentsOf:URL(fileURLWithPath:path)),archiveID:UUID().uuidString)
            assert(actual.plan.document.sources.filter{$0.role == .instrument}.count==7)
            assert(actual.plan.document.sources.filter{$0.role == .sharedBus}.count==2)
            let actualSources=actual.plan.document.sources
            let actualChain=actualSources.first{$0.name=="Organ shared effects"}!,actualRotary=actualSources.first{$0.name=="Shared rotary"}!
            let actualOrgans=actualSources.filter{$0.components?.first{$0.kind == .instrument}?.parameters["engine"]=="organ"}.map(\.id)
            assert(actualOrgans.count==2 && actualChain.upstreamSourceIDs==actualOrgans && actualRotary.upstreamSourceIDs?.first==actualChain.id)
            assert(actual.original.count>44 && actual.plan.document.valid)
        }
        print("PASS Nord program: independent section identities, base levels, saved scene, hard splits, original hashes, unresolved engines, shared scope, explicit reusable replacements, independent edits/reorder/save and actual replacement audio with Store-level split-boundary routing")
    }
}
