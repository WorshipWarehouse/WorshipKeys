import Foundation

@main struct ImportedSoundNameTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!),fm=FileManager.default
        _ = TestFixtures.sound()
        let wave=try Data(contentsOf:root.appendingPathComponent("Generated Fixture 0.wav"))
        for name in ["Grand Piano 3d.wav","Warm Pad.wav"] {try wave.write(to:root.appendingPathComponent(name))}
        func sampler(_ names:[String],_ user:String="")->String {
            let label=user.isEmpty ? "":"<UserName Value=\"\(user)\"/>"
            return "<MultiSampler>"+label+"<Player><MultiSampleMap><SampleParts>"+names.map{"<MultiSamplePart><RootKey Value=\"60\"/><SampleRef><FileRef><Name Value=\"\($0)\"/></FileRef></SampleRef></MultiSamplePart>"}.joined()+"</SampleParts></MultiSampleMap></Player></MultiSampler>"
        }
        func branch(_ role:String,_ name:String,_ low:Int,_ high:Int)->String {
            "<InstrumentBranchPreset><Name Value=\"\(role)\"/><ZoneSettings><KeyRange><Min Value=\"\(low)\"/><Max Value=\"\(high)\"/></KeyRange></ZoneSettings><DevicePresets><AbletonDevicePreset><Device>"+sampler([name])+"</Device></AbletonDevicePreset></DevicePresets></InstrumentBranchPreset>"
        }
        let xml="<Ableton><GroupDevicePreset><Device><InstrumentGroupDevice/></Device><BranchPresets>"+branch("Lower","Grand Piano 3d.wav",0,59)+branch("Higher","Warm Pad.wav",60,127)+"</BranchPresets></GroupDevicePreset></Ableton>"
        let bytes=Data(xml.utf8),file=root.appendingPathComponent("Performance.adg");try bytes.write(to:file)
        let report=try AbletonImport.inspect(bytes,name:"Performance")
        assert(report.sources.map(\.name)==["Grand Piano 3d","Warm Pad"] && report.sources.map(\.sourceLabel)==["Lower","Higher"])
        let authored=try AbletonImport.inspect(Data(("<Ableton><AbletonDevicePreset><Device>"+sampler(["Piano_C2.wav","Piano_C4.wav"],"Grand Piano 3d")+"</Device></AbletonDevicePreset></Ableton>").utf8),name:"Containing rack")
        assert(authored.sources[0].name=="Grand Piano 3d","Authored instrument names outrank zone filenames; a multisample must not be named after its first zone")
        let oneBranch=branch("Lower","Piano_C2.wav",0,127).replacingOccurrences(of:sampler(["Piano_C2.wav"]),with:sampler(["Piano_C2.wav","Piano_C4.wav"]))
        let wrapped=try AbletonImport.inspect(Data(("<Ableton><GroupDevicePreset><Name Value=\"Grand Piano 3d\"/><Device><InstrumentGroupDevice/></Device><BranchPresets>"+oneBranch+"</BranchPresets></GroupDevicePreset></Ableton>").utf8),name:"Lower")
        assert(wrapped.sources[0].name=="Grand Piano 3d","A single instrument preset's authored name must survive a generic chain label")
        assert(ImportedSoundNames.file("C:\\Samples\\Warm Pad.exs")=="Warm Pad" && ImportedSoundNames.file("Grand Piano 3d.aif.flac")=="Grand Piano 3d")
        let store=PerformanceStore()
        func wait()async throws {for _ in 0..<2000 where store.libraryImportBusy {try await Task.sleep(nanoseconds:5_000_000)};assert(!store.libraryImportBusy)}
        store.prepareAbletonSources(file,samples:root);try await wait()
        assert(store.abletonDeconstruction!.document.sources.prefix(2).map(\.name)==["Grand Piano 3d","Warm Pad"])
        assert(store.abletonDeconstruction!.document.sources[0].components!.contains{$0.parameters["sourceLabel"]=="Lower"})
        store.assembleAbletonStrips();assert(store.patch.layers.prefix(2).map(\.name)==["Grand Piano 3d","Warm Pad"])
        assert(store.librarySounds.map(\.name)==["Grand Piano 3d","Warm Pad"])
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        for note in [48,72] {
            store.panic();store.noteOn(note,velocity:0.8);var energy=0.0
            for _ in 0..<24 {let b=try store.audio.offlineBlock();for c in 0..<2 {for f in 0..<Int(b.frameLength) {let x=Double(b.floatChannelData![c][f]);assert(x.isFinite);energy+=x*x}}}
            assert(energy>0.001)
        }
        store.panic();store.stopAudio()
        // Recreate a valid older import whose automatic role labels reached its
        // layer, definition and library metadata. Audio files remain unchanged.
        var legacy=store.setlist;let patchIndex=legacy.patches.count-1
        var document=legacy.patches[patchIndex].deconstruction!,legacyEntries=store.librarySounds
        for i in 0..<2 {
            let role=i==0 ? "Lower":"Higher",old=legacy.patches[patchIndex].layers[i].external!
            var sound=old;sound.name=role
            legacy.patches[patchIndex].layers[i].name=role;legacy.patches[patchIndex].layers[i].external=sound
            let source=document.sources[i],definition=document.definitions.firstIndex{$0.id==source.definitionID}!
            if let component=document.sources[i].components?.firstIndex(where:{$0.kind == .instrument}) {document.sources[i].components![component].parameters.removeValue(forKey:"displayNameIsSourceSound")}
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys];let id=AssetDigest.sha256(try encoder.encode(sound))
            document.definitions[definition] = .init(id:id,sound:sound);document.sources[i].definitionID=id;document.sources[i].name=role;document.sources[i].stripState!.name=role
            legacyEntries[i].name=role;legacyEntries[i].sound=sound;legacyEntries[i].layer!.name=role;legacyEntries[i].layer!.external=sound
        }
        legacy.patches[patchIndex].deconstruction=document;try legacy.validate()
        let upgraded=try legacy.upgraded()
        assert(upgraded.patches[patchIndex].layers.prefix(2).map(\.name)==["Grand Piano 3d","Warm Pad"])
        assert(upgraded.patches[patchIndex].layers.map(\.id)==legacy.patches[patchIndex].layers.map(\.id))
        assert(upgraded.patches[patchIndex].deconstruction!.definitions==document.definitions,"Renaming labels must not mutate definitions or snapshot instrument identities")
        var custom=legacy;custom.patches[patchIndex].layers[0].name="My custom piano"
        let customUpgraded=try custom.upgraded();assert(customUpgraded.patches[patchIndex].layers[0].name=="My custom piano")
        let twice=try upgraded.upgraded();assert(twice.patches[patchIndex].deconstruction==upgraded.patches[patchIndex].deconstruction)
        try JSONEncoder().encode(legacy).write(to:root.appendingPathComponent("setlist.json"))
        try SoundLibrary(url:root.appendingPathComponent("sound-library.json")).write(legacyEntries)
        let restored=PerformanceStore()
        assert(restored.patch.layers.prefix(2).map(\.name)==["Grand Piano 3d","Warm Pad"])
        assert(restored.librarySounds.map(\.name)==["Grand Piano 3d","Warm Pad"])
        let persistedNames=try SoundLibrary(url:root.appendingPathComponent("sound-library.json")).read().map(\.name);assert(persistedNames==["Grand Piano 3d","Warm Pad"])
        restored.save();assert((try! Data(contentsOf:file))==bytes)
        assert((try! Data(contentsOf:root.appendingPathComponent("Grand Piano 3d.wav")))==wave)
        restored.panic();restored.stopAudio()
        // A library sound may have been prepared without ever joining a patch.
        // Its source ID must authenticate the archived preset before renaming it.
        var emptySet=Setlist();try JSONEncoder().encode(emptySet).write(to:root.appendingPathComponent("setlist.json"))
        var manual=legacyEntries[0];manual.id="my-explicit-label";manual.name="Lower";manual.layer!.name="My private sound"
        try SoundLibrary(url:root.appendingPathComponent("sound-library.json")).write(legacyEntries+[manual])
        let originalArchive=root.appendingPathComponent("Ableton Sources/"+legacyEntries[0].sourceArchiveID!+"/source.adg")
        try Data(xml.replacingOccurrences(of:"Grand Piano 3d",with:"Other Piano").utf8).write(to:originalArchive)
        let changedSource=PerformanceStore();assert(changedSource.librarySounds.prefix(2).map(\.name)==["Lower","Higher"],"A changed preset must not authenticate against the saved library source IDs")
        changedSource.panic();changedSource.stopAudio();try bytes.write(to:originalArchive)
        let unused=PerformanceStore()
        assert(unused.librarySounds.prefix(2).map(\.name)==["Grand Piano 3d","Warm Pad"])
        assert(unused.librarySounds.last!.name=="Lower" && unused.librarySounds.last!.layer!.name=="My private sound")
        unused.panic();unused.stopAudio()
        // MainStage channel/split names remain metadata; EXS filenames name sounds.
        let patch=root.appendingPathComponent("Named.patch");try fm.createDirectory(at:patch,withIntermediateDirectories:false)
        let metadata:[String:Any]=["patch":["engineNode":["name":"Performance"]],"channels":[["Filename":"Left.cst","Channel_name":"Lower"],["Filename":"Right.cst","Channel_name":"Higher"]]]
        try PropertyListSerialization.data(fromPropertyList:metadata,format:.binary,options:0).write(to:patch.appendingPathComponent("data.plist"))
        try TestFixtures.mainStageStrip(["Grand Piano 3d.exs"]).write(to:patch.appendingPathComponent("Left.cst"))
        try TestFixtures.mainStageStrip(["Warm Pad.exs"]).write(to:patch.appendingPathComponent("Right.cst"))
        var main=try MainStagePatch.inspect(patch);main.sourceArchiveID=UUID().uuidString
        assert(main.channels.map(\.name)==["Lower","Higher"] && main.channels.map(\.soundName)==["Grand Piano 3d","Warm Pad"])
        let mainPlan=try MainStagePatch.deconstruction(main,entries:[])
        assert(mainPlan.document.sources.map(\.name)==["Grand Piano 3d","Warm Pad"])
        assert(mainPlan.document.sources[0].components!.contains{$0.parameters["sourceChannelLabel"]=="Lower"})
        let mainArchive=UUID().uuidString,mainRoot=root.appendingPathComponent("MainStage Sources/"+mainArchive)
        var retainedMain=try MainStagePatch.retain(patch,to:mainRoot);retainedMain.sourceArchiveID=mainArchive
        var oldMain=legacyEntries[0];oldMain.id=try MainStagePatch.conversionID(retainedMain,channel:retainedMain.channels[0],variant:"fixture");oldMain.sourceArchiveID=mainArchive
        var nameBudget=16_000_000
        let oldMainName=try ImportedSoundNames.unusedMainStage(oldMain,base:root,remaining:&nameBudget);assert(oldMainName=="Grand Piano 3d")
        let declarationURL=mainRoot.appendingPathComponent("Source.patch/data.plist"),originalMainMetadata=try Data(contentsOf:declarationURL)
        var changedMetadata=metadata;changedMetadata["edited"]=true
        try PropertyListSerialization.data(fromPropertyList:changedMetadata,format:.binary,options:0).write(to:declarationURL)
        nameBudget=16_000_000
        let changedMainName=try ImportedSoundNames.unusedMainStage(oldMain,base:root,remaining:&nameBudget);assert(changedMainName==nil,"Changed channel metadata must not match a v2 conversion identity")
        try originalMainMetadata.write(to:declarationURL)
        // Nord decoded sound dependencies, not engine-section labels, name strips.
        var raw=Data(repeating:0,count:44);raw.replaceSubrange(0..<4,with:Data("CBIN".utf8))
        var piano:[String:Any]=["kind":"piano","id":"A","enabled":true,"volume":["value":"0.0 dB"],"kbZones":"1111","pianoModelId":1,"pianoModelName":"Grand Piano 3d"]
        var synth=piano;synth["kind"]="synth";synth["source"]="samples";synth["sample"]=["id":2,"name":"Warm Pad"];synth.removeValue(forKey:"pianoModelName")
        let envelope:[String:Any]=["schema":NordProgram.schema,"model":"ns4","decoder":["repository":"WorshipWarehouse/opennord","revision":String(repeating:"a",count:40),"license":"AGPL-3.0-or-later"],"source":["bytes":raw.base64EncodedString(),"sha256":AssetDigest.sha256(raw),"fileName":"Sunday Setup.ns4p"],"program":["parsed":true,"kind":"program","name":"Setup","activeScene":"I","layers":[piano,synth]],"parameters":[[String:Any]]()]
        let nord=try NordProgram.preview(JSONSerialization.data(withJSONObject:envelope),archiveID:UUID().uuidString)
        assert(nord.plan.document.sources.map(\.name)==["Grand Piano 3d","Warm Pad"])
        assert(nord.plan.document.sources[0].components!.contains{$0.parameters["section"]=="Piano A"})
        // Archived authored names recover older multisample labels without
        // choosing an arbitrary zone filename. Changed archives are refused.
        let archiveID=UUID().uuidString
        let multi=try await AbletonImport.prepare(authored,sampleRoot:root,library:root.appendingPathComponent("Missing map assets"),archiveID:archiveID)
        let multiArchive=root.appendingPathComponent("Ableton Sources/"+archiveID)
        try AbletonImport.retain(authored,to:multiArchive)
        var oldMulti=try multi.plan.assemble();oldMulti.layers[0].name="Lower"
        oldMulti.deconstruction!.sources[0].name="Lower";oldMulti.deconstruction!.sources[0].stripState!.name="Lower"
        let component=oldMulti.deconstruction!.sources[0].components!.firstIndex{$0.kind == .instrument}!
        oldMulti.deconstruction!.sources[0].components![component].parameters.removeValue(forKey:"displayNameIsSourceSound")
        var budget=16_000_000
        let recovered=try ImportedSoundNames.archived(oldMulti.deconstruction!,base:root,remaining:&budget)
        assert(recovered[oldMulti.deconstruction!.sources[0].id]=="Grand Piano 3d")
        let sourceFile=multiArchive.appendingPathComponent("source.adg"),savedBytes=try Data(contentsOf:sourceFile)
        try Data("changed archive".utf8).write(to:sourceFile)
        do {_ = try ImportedSoundNames.archived(oldMulti.deconstruction!,base:root,remaining:&budget);fatalError("Changed name archive trusted")}catch{}
        try savedBytes.write(to:sourceFile)
        var oldSet=Setlist();oldSet.patches=[oldMulti];try oldSet.validate()
        let unresolvedNames=try oldSet.upgraded();assert(unresolvedNames.patches[0].layers[0].name=="Lower","A multisample must not be renamed after an arbitrary zone")
        try JSONEncoder().encode(oldSet).write(to:root.appendingPathComponent("setlist.json"))
        let recoveredStore=PerformanceStore()
        assert(recoveredStore.patch.layers[0].name=="Grand Piano 3d","Startup must recover the authored name from the verified source archive")
        let oldSession=root.appendingPathComponent("Older imported session.json");try JSONEncoder().encode(oldSet).write(to:oldSession)
        recoveredStore.load(oldSession)
        assert(recoveredStore.patch.layers[0].name=="Grand Piano 3d","Opening an older setlist must refresh names as startup does")
        recoveredStore.panic();recoveredStore.stopAudio()
        // New source names that happen to equal a role label are legitimate file
        // names and must not be guessed into a different sound on future loads.
        var legitimate=upgraded;let sourceIndex=legitimate.patches[patchIndex].deconstruction!.sources.firstIndex{$0.role == .instrument}!
        legitimate.patches[patchIndex].layers[0].name="Lower";legitimate.patches[patchIndex].deconstruction!.sources[sourceIndex].name="Lower"
        let marked=try legitimate.upgraded();assert(marked.patches[patchIndex].layers[0].name=="Lower")
        print("PASS source names: Grand Piano 3d/Warm Pad across Ableton/MainStage/Nord, original role metadata, multisample authored names, native audio, legacy session/catalog correction, custom-name preservation, stable IDs/definitions, idempotence and unchanged source bytes")
    }
}
