import Foundation
import zlib

@main struct AbletonDeconstructionTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        _ = TestFixtures.sound()
        let audio=root.appendingPathComponent("Generated Fixture 0.wav")
        func part(_ name:String,_ low:Int,_ high:Int)->String {
            "<MultiSamplePart><IsActive Value=\"true\"/><RootKey Value=\"60\"/><VelocityRange><Min Value=\"\(low)\"/><Max Value=\"\(high)\"/></VelocityRange><SampleRef><FileRef><Name Value=\"\(name)\"/></FileRef></SampleRef></MultiSamplePart>"
        }
        func branch(_ name:String,_ low:Int,_ high:Int,_ gain:Double,_ parts:String)->String {
            "<InstrumentBranchPreset><Name Value=\"\(name)\"/><ZoneSettings><KeyRange><Min Value=\"\(low)\"/><Max Value=\"\(high)\"/></KeyRange></ZoneSettings><MixerPreset><AbletonDevicePreset><Device><AudioBranchMixerDevice><Volume><Manual Value=\"\(gain)\"/></Volume></AudioBranchMixerDevice></Device></AbletonDevicePreset></MixerPreset><DevicePresets><AbletonDevicePreset><Device><MultiSampler><Player><MultiSampleMap><SampleParts>\(parts)</SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset></DevicePresets></InstrumentBranchPreset>"
        }
        let xml="<Ableton><GroupDevicePreset><Name Value=\"Generated rack\"/><Device><InstrumentGroupDevice/></Device><BranchPresets>"+branch("Lower",0,59,0.6,part(audio.lastPathComponent,1,63)+part(audio.lastPathComponent,64,127))+branch("Upper",60,127,0.3,part(audio.lastPathComponent,1,127))+branch("Missing",0,127,1,part("Missing.wav",1,127))+"</BranchPresets></GroupDevicePreset></Ableton>"
        let bytes=Data(xml.utf8),report=try AbletonImport.inspect(bytes,name:"Generated ADG")
        assert(report.sources.count==3 && report.sources[0].node.all("MultiSamplePart").count==2)
        assert(report.sources.map(\.name)==["Generated Fixture 0","Generated Fixture 0","Missing"])
        let again=try AbletonImport.inspect(bytes,name:"Generated ADG");assert(again.sources.map(\.id)==report.sources.map(\.id))
        for invalid in ["<!DOCTYPE Ableton [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><Ableton>&x;</Ableton>","<Ableton><LiveSet/></Ableton>","<Ableton>"] {
            do {_ = try AbletonImport.inspect(Data(invalid.utf8),name:"Bad");fatalError("Unsafe/malformed XML accepted")}catch{}
        }
        let gzip=root.appendingPathComponent("Generated.adg")
        guard let handle=gzopen(gzip.path,"wb") else{fatalError("Cannot create generated gzip fixture")}
        let written=bytes.withUnsafeBytes{gzwrite(handle,$0.baseAddress,UInt32($0.count))}
        assert(written==bytes.count && gzclose(handle)==Z_OK)
        let compressed=try Data(contentsOf:gzip)
        let compressedReport=try AbletonImport.inspect(compressed,name:"Generated compressed rack")
        assert(compressedReport.sources.map(\.name)==report.sources.map(\.name))
        for invalid in [Data(compressed.dropLast(8)),compressed+compressed,Data(xml.utf16.map{UInt8(truncatingIfNeeded:$0)}.flatMap{[$0,UInt8(0)]})] {
            do {_ = try AbletonImport.inspect(invalid,name:"Bad compressed/encoded rack");fatalError("Truncated/concatenated gzip or UTF-16 accepted")}catch{}
        }
        let store=PerformanceStore(),library=store.audio.externalRack!.libraryURL,archive=UUID().uuidString
        let prepared=try await AbletonImport.prepare(report,sampleRoot:root,library:library,archiveID:archive)
        assert(prepared.plan.document.sources.count==4 && prepared.plan.document.definitions.count==2)
        assert(prepared.assets.filter{$0.pathExtension=="wav"}.count==1,"Different instruments reuse one copied sample asset")
        assert(prepared.plan.document.sources[2].status == .missingAssets)
        assert(prepared.plan.document.sources[3].role == .sharedBus && prepared.plan.document.sources[3].components!.allSatisfy{$0.destination == .sourceArchive})
        let first=prepared.plan.preparedLayers[report.sources[0].id]!
        let map=try StageKeysSampler.map(first.external!,library:library)
        assert(map.zones.allSatisfy{$0.low==0 && $0.high==127},"Performance key splits must not clip reusable instrument zones")
        assert(map.zones.count==2 && map.layerCount==1,"Velocity groups remain inside the sampler definition")
        let archiveURL=root.appendingPathComponent("Ableton Sources/"+archive)
        try AbletonImport.retain(report,to:archiveURL)
        assert((try! Data(contentsOf:archiveURL.appendingPathComponent("source.adg")))==bytes)
        let patch=try prepared.plan.assemble()
        store.setlist.patches.append(patch);store.choose(store.setlist.patches.count-1)
        assert(store.patch.layers.prefix(3).map(\.name)==["Generated Fixture 0","Generated Fixture 0","Missing"])
        assert(store.patch.layers[0].high==59 && store.patch.layers[1].low==60 && store.patch.layers[0].gain==0.6 && store.patch.layers[1].gain==0.3)
        let untouched=store.patch.layers[1];store.setGain(0,0.4);assert(store.patch.layers[1]==untouched)
        store.save()
        let restored=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(restored.patches.last!.layers==store.patch.layers && restored.patches.last!.deconstruction==store.patch.deconstruction)
        assert(store.saveSoundToLibrary(store.patch.layers[0],index:0))
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        var lower=store.patch.layers[0];lower.pan = -1;store.commitLayer(0,lower)
        var upper=store.patch.layers[1];upper.pan=1;store.commitLayer(1,upper)
        func render(_ note:Int)throws->(Double,Double) {
            store.panic();store.noteOn(note,velocity:0.8)
            for _ in 0..<4 {_ = try store.audio.offlineBlock()}
            var energy=[0.0,0.0]
            for _ in 0..<24 {let buffer=try store.audio.offlineBlock();for c in 0..<2 {for f in 0..<Int(buffer.frameLength) {let x=Double(buffer.floatChannelData![c][f]);assert(x.isFinite);energy[c]+=x*x}}}
            store.noteOff(note);return (energy[0],energy[1])
        }
        let a=try render(59),b=try render(60)
        assert(a.0>0.001 && a.1<a.0*0.0001 && b.1>0.001 && b.0<b.1*0.0001)
        store.panic();store.stopAudio()
        print("PASS Ableton selective backend: independent samplers, internal velocity zones, managed shared audio, missing-source continuation, hierarchy report, exact archive, independent edits/save and real split-routed playback")
    }
}
