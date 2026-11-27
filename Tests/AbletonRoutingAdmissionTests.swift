import Foundation

@main struct AbletonRoutingAdmissionTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        _ = TestFixtures.sound()
        let sampler="<MultiSampler><UserName Value=\"Arbitrary routed tone\"/><Player><MultiSampleMap><SampleParts><MultiSamplePart><RootKey Value=\"60\"/><SampleRef><FileRef><Name Value=\"Generated Fixture 0.wav\"/></FileRef></SampleRef></MultiSamplePart></SampleParts></MultiSampleMap></Player></MultiSampler>"
        func output(_ target:String)->String {"<AudioOutputRouting><Target Value=\"\(target)\"/><UpperDisplayString Value=\"Recorded destination\"/><LowerDisplayString Value=\"Source label\"/></AudioOutputRouting>"}
        func track(_ id:Int,_ route:String,_ group:Int = -1,_ sends:String="")->String {"<MidiTrack Id=\"\(id)\"><Name><EffectiveName Value=\"Track \(id)\"/></Name><TrackGroupId Value=\"\(group)\"/><DeviceChain>\(route)<Mixer><Sends>\(sends)</Sends></Mixer><DeviceChain><Devices>\(sampler)</Devices></DeviceChain></DeviceChain></MidiTrack>"}
        let sends="<TrackSendHolder Id=\"6\"><Send><Manual Value=\"0.375\"/></Send></TrackSendHolder>"
        let group="<GroupTrack Id=\"90\"><Name><EffectiveName Value=\"Routed group\"/></Name><TrackGroupId Value=\"-1\"/><DeviceChain>"+output("AudioOut/External/S2")+"</DeviceChain></GroupTrack>"
        let returned="<ReturnTrack Id=\"77\"><Name><EffectiveName Value=\"Source shared return\"/></Name><DeviceChain>"+output("AudioOut/Master")+"<Mixer><Sends>"+sends+"</Sends></Mixer></DeviceChain></ReturnTrack>"
        let routes=[output("AudioOut/Master"),output("AudioOut/External/S0"),output("AudioOut/Track.77"),output("AudioOut/None"),"<AudioOutputRouting><Target Value=\"AudioOut/Master\"/><Target Value=\"AudioOut/External/S0\"/></AudioOutputRouting>","<AudioOutputRouting/>",output("AudioOut/Master")+output("AudioOut/External/S0"),""]
        let xml=Data(("<Ableton><LiveSet><Tracks>"+routes.enumerated().map{track($0.offset+1,$0.element,-1,$0.offset==0 ? sends:"")}.joined()+group+track(9,output("AudioOut/Master"),90)+returned+"</Tracks><MasterTrack/></LiveSet></Ableton>").utf8)
        let largeSends=(0..<30).map{"<TrackSendHolder Id=\"\($0)\"><Send><Manual Value=\""+String(repeating:"9",count:3000)+"\"/></Send></TrackSendHolder>"}.joined()
        let boundedXML=Data(("<Ableton><LiveSet><Tracks>"+track(50,output("AudioOut/Master"),-1,largeSends)+"</Tracks></LiveSet></Ableton>").utf8)
        let boundedReport=try AbletonImport.inspect(boundedXML,name:"Bounded source previews")
        let boundedTrack=boundedReport.root.at("LiveSet/Tracks")!.children[0],preview=AbletonImport.routingParameters(boundedTrack)
        assert(preview["sourceSendCount"]=="30" && preview["sendPreviewLimit"] != nil && preview["rawSend24/id"]==nil)
        assert(preview.values.allSatisfy{$0.count<=2000} && preview["rawSend0/Manual"]!.hasSuffix("[truncated; original retained]"))
        let report=try AbletonImport.inspect(xml,name:"Generated output routing")
        assert(report.sources.count==9 && report.sources[0].supported && report.sources[7].supported)
        assert((1...6).allSatisfy{!report.sources[$0].supported && report.sources[$0].routingIssue != nil})
        assert(report.sources[8].routingIssue?.contains("External/S2")==true,"A parent's explicit unmapped output must not become app master output")
        let store=PerformanceStore(),library=store.audio.externalRack!.libraryURL,archiveID=UUID().uuidString
        defer{store.stopAudio()}
        let missingXML=("<Ableton><LiveSet><Tracks>"+track(99,output("AudioOut/Master"))+"</Tracks></LiveSet></Ableton>").replacingOccurrences(of:"Generated Fixture 0.wav",with:"Absent.wav")
        let missingReport=try AbletonImport.inspect(Data(missingXML.utf8),name:"Missing instrument, known output")
        let missing=try await AbletonImport.prepare(missingReport,sampleRoot:root,library:library,archiveID:UUID().uuidString)
        let missingRouting=missing.plan.document.sources[0].components!.first{$0.kind == .routing}!
        assert(missingRouting.classification == .missingAssets && missingRouting.destination == .sourceArchive && missingRouting.detail.contains("not active"))
        assert(missingRouting.parameters["instrumentPreparation"]=="Unresolved definition")
        let first=try await AbletonImport.prepare(report,sampleRoot:root,library:library,archiveID:archiveID)
        let instrumentSources=first.plan.document.sources.filter{$0.role == .instrument}
        assert(instrumentSources.count==9 && instrumentSources.filter{$0.status == .translated}.count==2)
        let healthy=first.plan.preparedLayers[report.sources[0].id]!
        assert(healthy.loaded)
        let sourceRouting=instrumentSources[0].components!.first{$0.kind == .routing}!
        assert(sourceRouting.parameters["AudioOutputRouting/Target"]=="AudioOut/Master" && sourceRouting.destination == .strip)
        assert(sourceRouting.parameters["rawSend0/id"]=="6" && sourceRouting.parameters["rawSend0/Manual"]=="0.375")
        assert(healthy.audioRouting.sharedHallSend==0,"Raw source send values must not be guessed as native hall amounts")
        let missingRoute=instrumentSources[7].components!.first{$0.kind == .routing}!
        assert(missingRoute.classification == .unsupported && missingRoute.destination == .sourceArchive && missingRoute.detail.contains("unverified"))
        let shared=first.plan.document.sources.first{$0.name=="Source shared return"}!
        assert(shared.role == .sharedBus && shared.destinationLayerID==nil)
        assert(shared.components![0].parameters["AudioOutputRouting/Target"]=="AudioOut/Master" && shared.components![0].parameters["rawSend0/Manual"]=="0.375")
        // A legacy library entry may have been prepared by an older importer
        // before explicit output admission existed. Keep it, but do not silently
        // reuse it to bypass the newly detected source-routing issue.
        let legacy=LibrarySound(id:"ableton-source-"+report.sources[1].id,name:"Retained older conversion",collection:"Fixtures",sound:healthy.external,layer:healthy)
        let libraryFile=SoundLibrary(url:root.appendingPathComponent("legacy-library.json"));try libraryFile.write([legacy])
        let libraryBytes=try Data(contentsOf:libraryFile.url)
        let again=try await AbletonImport.prepare(report,sampleRoot:root,library:library,archiveID:archiveID,existing:[legacy])
        let blocked=again.plan.document.sources.first{$0.id==report.sources[1].id}!
        assert(blocked.status == .unsupported && again.plan.preparedLayers[blocked.id]?.loaded != true)
        assert((try! Data(contentsOf:libraryFile.url))==libraryBytes)
        let archive=root.appendingPathComponent("Retained source");try AbletonImport.retain(report,to:archive)
        assert((try! Data(contentsOf:archive.appendingPathComponent("source.als")))==xml)
        let patch=try again.plan.assemble();store.setlist.patches.append(patch);store.choose(store.setlist.patches.count-1)
        assert(store.patch.layers[0].loaded && !store.patch.layers[1].loaded && store.patch.layers[7].loaded)
        store.save();let reopened=PerformanceStore();defer{reopened.stopAudio()}
        assert(reopened.patch.deconstruction==store.patch.deconstruction && reopened.patch.layers==store.patch.layers)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        func energy(_ channel:Int)throws->Double {
            store.panic();for _ in 0..<8 {_ = try store.audio.offlineBlock()}
            store.audio.externalRack!.noteOn(channel:channel,key:60,pitch:60,velocity:0.7,sourceID:100)
            var sum=0.0
            for _ in 0..<24 {let out=try store.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(out.frameLength){let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}}
            return sum
        }
        let audible=try energy(0),silent=try energy(1)
        assert(audible>0.001 && silent<1e-12,"Healthy source must render while explicitly unmapped output stays silent: \(audible), \(silent)")
        assert((try! Data(contentsOf:archive.appendingPathComponent("source.als")))==xml)
        print("PASS source routing admission: explicit non-master/ambiguous/parent outputs stay unresolved, healthy native audio continues, cache cannot bypass policy, raw output/send context and shared scope persist, missing metadata stays unverified, exact source/library bytes retained")
    }
}
