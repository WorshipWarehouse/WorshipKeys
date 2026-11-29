import Foundation
import zlib

@main struct AbletonLiveSetTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!),fm=FileManager.default
        _ = TestFixtures.sound()
        func part(_ file:String,_ a:Int=1,_ b:Int=127)->String {"<MultiSamplePart><RootKey Value=\"60\"/><VelocityRange><Min Value=\"\(a)\"/><Max Value=\"\(b)\"/></VelocityRange><SampleRef><FileRef><Name Value=\"\(file)\"/></FileRef></SampleRef></MultiSamplePart>"}
        func sampler(_ parts:String)->String {"<MultiSampler><Player><MultiSampleMap><SampleParts>\(parts)</SampleParts></MultiSampleMap></Player></MultiSampler>"}
        func mixer(_ gain:Double,_ pan:Double=0)->String {"<Volume><Manual Value=\"\(gain)\"/></Volume><Panorama><Manual Value=\"\(pan)\"/></Panorama><Speaker><Manual Value=\"true\"/></Speaker>"}
        func branch(_ name:String,_ a:Int,_ b:Int,_ pan:Double,_ parts:String)->String {"<InstrumentBranch><Name Value=\"\(name)\"/><ZoneSettings><KeyRange><Min Value=\"\(a)\"/><Max Value=\"\(b)\"/></KeyRange></ZoneSettings><MixerDevice>\(mixer(0.5,pan))</MixerDevice><DeviceChain><MidiToAudioDeviceChain><Devices>\(sampler(parts))</Devices></MidiToAudioDeviceChain></DeviceChain></InstrumentBranch>"}
        func track(_ id:Int,_ name:String,_ group:Int,_ gain:Double,_ devices:String)->String {"<MidiTrack Id=\"\(id)\"><Name><EffectiveName Value=\"\(name)\"/></Name><TrackGroupId Value=\"\(group)\"/><DeviceChain><Mixer>\(mixer(gain))</Mixer><DeviceChain><Devices>\(devices)</Devices></DeviceChain></DeviceChain></MidiTrack>"}
        let name="Generated Fixture 0.wav"
        let rack="<InstrumentGroupDevice><Branches>"+branch("Lower",0,59,-1,part(name,1,63)+part(name,64,127))+branch("Upper",60,127,1,part(name))+"</Branches></InstrumentGroupDevice>"
        let group="<GroupTrack Id=\"100\"><Name><EffectiveName Value=\"Shared group\"/></Name><TrackGroupId Value=\"-1\"/><DeviceChain><Mixer>\(mixer(0.5))</Mixer></DeviceChain></GroupTrack>"
        let returned="<ReturnTrack Id=\"5\"><Name><EffectiveName Value=\"Shared return\"/></Name><DeviceChain><DeviceChain><Devices>\(sampler(part(name)))</Devices></DeviceChain></DeviceChain></ReturnTrack>"
        let xml="<Ableton><LiveSet><Tracks>"+group+track(1,"Keys",100,0.8,rack)+track(2,"Missing",-1,1,sampler(part("Missing.wav")))+track(3,"Unknown synth",-1,1,"<Operator/>")+returned+"</Tracks><MasterTrack/></LiveSet></Ableton>"
        let bytes=Data(xml.utf8),report=try AbletonImport.inspect(bytes,name:"Generated set")
        assert(report.isLiveSet && report.archiveFile=="source.als" && report.sources.count==4)
        assert(report.sources.map(\.name)==["Generated Fixture 0","Generated Fixture 0","Missing","Unknown synth"])
        assert(report.sources[0].low==0 && report.sources[0].high==59 && abs(report.sources[0].gain-0.2)<0.00001 && report.sources[0].pan == -1)
        assert(report.sources[1].low==60 && report.sources[1].pan==1)
        assert(!report.sources[3].supported,"A whole opaque track chain stays unresolved; effect nodes are not instruments")
        let unnamed=try AbletonImport.inspect(Data(xml.replacingOccurrences(of:"<Name Value=\"Lower\"/>",with:"<Name Value=\"\"/>").utf8),name:"Unnamed chain")
        assert(unnamed.sources[0].supported && !unnamed.sources[0].name.isEmpty,"Blank chain names receive a display fallback without losing a playable source")
        let bad=xml.replacingOccurrences(of:"<Manual Value=\"0.8\"/>",with:"<Manual Value=\"8.0\"/>")
        let badReport=try AbletonImport.inspect(Data(bad.utf8),name:"Unrepresentable track")
        assert(!badReport.sources[0].supported && !badReport.sources[1].supported && badReport.sources.count==4,"One unsupported track retains descriptors without aborting other sources")
        let drum="<DrumGroupDevice><Branches><DrumBranch><DeviceChain><MidiToAudioDeviceChain><Devices>"+sampler(part(name))+sampler(part(name))+"</Devices></MidiToAudioDeviceChain></DeviceChain></DrumBranch></Branches></DrumGroupDevice>"
        let drumReport=try AbletonImport.inspect(Data(("<Ableton><LiveSet><Tracks>"+track(9,"Drum rack",-1,1,drum)+"</Tracks></LiveSet></Ableton>").utf8),name:"Drum context")
        assert(drumReport.sources.count==1 && !drumReport.sources[0].supported,"Untranslated drum-note ownership must not turn every cell/sample into a strip")
        let emptyXML="<Ableton><LiveSet><Tracks>"+track(8,"Empty MIDI track",-1,1,"")+"</Tracks><MasterTrack/></LiveSet></Ableton>"
        let empty=try AbletonImport.inspect(Data(emptyXML.utf8),name:"Empty set")
        assert(empty.sources.isEmpty,"An empty MIDI track is not an invented instrument")
        let emptyPlan=try await AbletonImport.prepare(empty,sampleRoot:root,library:root.appendingPathComponent("Empty assets"),archiveID:UUID().uuidString)
        assert(emptyPlan.plan.document.sources.allSatisfy{$0.role != .instrument} && emptyPlan.plan.document.findings.contains{$0.contains("no recoverable instrument")})
        do {_ = try emptyPlan.plan.assemble();fatalError("Empty set made a playable patch")}catch{}
        let project = root.appendingPathComponent("Collected Project", isDirectory: true)
        let presets = project.appendingPathComponent("Presets", isDirectory: true)
        let samples = project.appendingPathComponent("Samples/Processed", isDirectory: true)
        for directory in [presets, samples, project.appendingPathComponent("Ableton Project Info", isDirectory: true)] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let localAudio = samples.appendingPathComponent(name)
        try fm.copyItem(at: root.appendingPathComponent(name), to: localAudio)
        let reference = """
        <MultiSamplePart><RootKey Value="60"/><SampleRef><FileRef><RelativePath Value="Samples/Processed/\(name)"/><Path Value="/Unavailable/Original/\(name)"/></FileRef></SampleRef></MultiSamplePart>
        """
        let collected = presets.appendingPathComponent("Collected.adg")
        try Data(("<Ableton>" + sampler(reference) + "</Ableton>").utf8).write(to: collected)
        assert(AbletonImport.projectSampleRoot(for: collected) == project)
        let automatic = PerformanceStore()
        let before = automatic.setlist.patches.count
        automatic.importSelectedSources([collected], as: .ableton)
        for _ in 0..<2000 where automatic.isImportingSources { try await Task.sleep(nanoseconds: 5_000_000) }
        assert(automatic.setlist.patches.count == before + 1 && automatic.setlist.patches.last?.layers.first?.loaded == true, automatic.libraryImportProgress ?? "Collected preset did not render")
        func selectedZone(_ index: Int, relative: String) -> String {
            """
            <MultiSamplePart><RootKey Value="60"/><SelectorRange><Min Value="\(index)"/><Max Value="\(index)"/><CrossfadeMin Value="\(index)"/><CrossfadeMax Value="\(index)"/></SelectorRange><SustainLoop><Mode Value="0"/><Crossfade Value="100"/></SustainLoop><SampleRef><FileRef><RelativePath Value="\(relative)"/></FileRef></SampleRef></MultiSamplePart>
            """
        }
        let selectedPreset = presets.appendingPathComponent("Selector.adg")
        let selector = "<SampleSelector><Manual Value=\"1\"/></SampleSelector>"
        let selectedMap = sampler(selectedZone(0, relative: "Samples/Missing.wav") + selectedZone(1, relative: "Samples/Processed/" + name))
            .replacingOccurrences(of: "<Player>", with: "<Player>" + selector)
        try Data(("<Ableton>" + selectedMap + "</Ableton>").utf8).write(to: selectedPreset)
        automatic.importSelectedSources([selectedPreset, collected], as: .ableton)
        for _ in 0..<2000 where automatic.isImportingSources { try await Task.sleep(nanoseconds: 5_000_000) }
        let pair = automatic.setlist.patches.suffix(2)
        assert(pair.map(\.name) == ["Selector · Imported", "Collected · Imported"], automatic.libraryImportProgress ?? "Batch lost a preset")
        assert(pair.allSatisfy { $0.layers.first?.loaded == true })
        assert(pair.first?.deconstruction?.sources.first?.findings.contains { $0.contains("saved sample selector position 1") } == true)
        let wide = project.appendingPathComponent("Wide.als")
        let wideTracks = (0..<16).map { track(200 + $0, "Track \($0)", -1, 1, sampler(reference)) }.joined()
        try Data(("<Ableton><LiveSet><Tracks>" + wideTracks + "</Tracks><MasterTrack/></LiveSet></Ableton>").utf8).write(to: wide)
        automatic.importSelectedSources([wide], as: .ableton)
        for _ in 0..<2000 where automatic.isImportingSources { try await Task.sleep(nanoseconds: 5_000_000) }
        let parts = automatic.setlist.patches.suffix(2)
        assert(parts.map { $0.layers.filter(\.loaded).count } == [15, 1], automatic.libraryImportProgress ?? "Wide set did not split")
        assert(parts.allSatisfy { $0.deconstruction?.sources.filter { $0.role == .instrument }.count == 16 })
        let compressed=root.appendingPathComponent("Generated.als")
        guard let gz=gzopen(compressed.path,"wb") else{fatalError("Generated gzip unavailable")}
        let count=bytes.withUnsafeBytes{gzwrite(gz,$0.baseAddress,UInt32($0.count))};assert(count==bytes.count && gzclose(gz)==Z_OK)
        let originalBytes=try Data(contentsOf:compressed),store=PerformanceStore()
        func wait()async throws {for _ in 0..<2000 where store.libraryImportBusy {try await Task.sleep(nanoseconds:5_000_000)};assert(!store.libraryImportBusy)}
        store.prepareAbletonSources(compressed,samples:root);try await wait()
        guard let plan=store.abletonDeconstruction else{fatalError(store.libraryImportProgress ?? "No set review")}
        assert(plan.document.format=="Ableton Live Set selective" && plan.document.sources.filter{$0.role == .instrument}.count==4)
        assert(plan.document.definitions.count==2 && plan.document.sources.filter{$0.role == .master}.count==1)
        assert(plan.document.sources.filter{$0.role != .instrument}.allSatisfy{$0.components!.allSatisfy{$0.destination == .sourceArchive}},"Shared context is never duplicated into strip inserts")
        let library=store.audio.externalRack!.libraryURL,lower=plan.preparedLayers[plan.document.sources[0].id]!
        let map=try StageKeysSampler.map(lower.external!,library:library)
        assert(map.zones.count==2 && map.zones.allSatisfy{$0.low==0 && $0.high==127},"Velocity/sample regions stay reusable inside the definition")
        let archive=root.appendingPathComponent("Ableton Sources/"+plan.document.sourceArchiveID+"/source.als")
        assert((try! Data(contentsOf:archive))==originalBytes,"Keep original compressed set bytes, not reconstructed XML")
        store.assembleAbletonStrips()
        assert(store.patch.layers.prefix(2).allSatisfy(\.loaded) && !store.patch.layers[2].loaded && !store.patch.layers[3].loaded)
        let second=store.patch.layers[1];store.setGain(0,0.35);assert(store.patch.layers[1]==second)
        assert(store.saveSoundToLibrary(store.patch.layers[0],index:0));store.save()
        let saved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(saved.patches.last!.layers==store.patch.layers && saved.patches.last!.deconstruction==store.patch.deconstruction)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        func render(_ note:Int)throws->(Double,Double) {
            store.panic();store.noteOn(note,velocity:0.8);for _ in 0..<8 {_ = try store.audio.offlineBlock()}
            var energy=[0.0,0.0]
            for _ in 0..<24 {let buffer=try store.audio.offlineBlock();for c in 0..<2 {for f in 0..<Int(buffer.frameLength) {let sample=Double(buffer.floatChannelData![c][f]);assert(sample.isFinite);energy[c]+=sample*sample}}}
            store.noteOff(note);return (energy[0],energy[1])
        }
        let a=try render(59),b=try render(60)
        assert(a.0>0.001 && a.1<a.0*0.0001 && b.1>0.001 && b.0<b.1*0.0001,"Set track/rack splits and stereo must reach actual rendering")
        store.panic();store.stopAudio()
        assert((try! Data(contentsOf:compressed))==originalBytes)
        print("PASS Live Set: track/group/rack structure, levels/pan/splits, internal zones, opaque/missing-source continuation, drum/empty-track boundaries, shared scope, exact gzip archive, review/save/reopen and actual stereo audio")
    }
}
