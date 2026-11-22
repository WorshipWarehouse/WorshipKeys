import Foundation

@main struct AbletonSamplerControlTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let original=TestFixtures.sound(),sourceFile=root.appendingPathComponent("Generated Fixture 0.wav"),originalBytes=try Data(contentsOf:sourceFile)
        func part(_ volume:Double,_ pan:Double,_ detune:Double,_ lo:Int,_ hi:Int)->String {
            "<MultiSamplePart><RootKey Value=\"60\"/><VelocityRange><Min Value=\"\(lo)\"/><Max Value=\"\(hi)\"/></VelocityRange><Volume Value=\"\(volume)\"/><Panorama Value=\"\(pan)\"/><Detune Value=\"\(detune)\"/><SampleRef><FileRef><Name Value=\"Generated Fixture 0.wav\"/></FileRef></SampleRef></MultiSamplePart>"
        }
        func device(_ name:String,_ transpose:String,_ fine:String,_ volume:String,_ attack:String,_ depth:String,_ parts:String)->String {
            "<AbletonDevicePreset><Device><MultiSampler><UserName Value=\"\(name)\"/><Pitch><TransposeKey><Manual Value=\"\(transpose)\"/></TransposeKey><TransposeFine><Manual Value=\"\(fine)\"/></TransposeFine></Pitch><VolumeAndPan><Volume><Manual Value=\"\(volume)\"/></Volume><VolumeVelScale><Manual Value=\"\(depth)\"/></VolumeVelScale><Envelope><AttackTime><Manual Value=\"\(attack)\"/></AttackTime><DecayTime><Manual Value=\"0\"/></DecayTime><SustainLevel><Manual Value=\"1\"/></SustainLevel><ReleaseTime><Manual Value=\"250\"/></ReleaseTime></Envelope></VolumeAndPan><Player><MultiSampleMap><SampleParts>\(parts)</SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset>"
        }
        let controlled=device("Controlled","12","25","-6","500","0",part(0.5,-1,0,1,63)+part(0.25,1,75,64,127))
        let baseline=device("Baseline","0","0","0","0","0",part(1,-1,0,1,127))
        let invalid=device("Bad tuning","12.5","0","0","0","0",part(1,0,0,1,127))
        let zero=device("Silent zone","0","0","0","0","0",part(0,0,0,1,127))
        let xml=Data(("<Ableton>"+controlled+baseline+invalid+zero+"</Ableton>").utf8)
        let report=try AbletonImport.inspect(xml,name:"Generated sampler controls"),store=PerformanceStore(),library=store.audio.externalRack!.libraryURL
        let prepared=try await AbletonImport.prepare(report,sampleRoot:root,library:library,archiveID:UUID().uuidString)
        assert(prepared.plan.document.definitions.count==3 && prepared.plan.document.sources[2].status == .unsupported,prepared.plan.document.sources.flatMap(\.findings).joined(separator:"; "))
        let sound=prepared.plan.preparedLayers[report.sources[0].id]!.external!
        let bytes=try Data(contentsOf:library.appendingPathComponent(sound.fileName!)),state=try PropertyListSerialization.propertyList(from:bytes,format:nil) as! [String:Any]
        let native=((state["Instrument"] as! [String:Any])["Layers"] as! [[String:Any]])[0],zones=native["Zones"] as! [[String:Any]]
        assert(zones.count==2 && zones.allSatisfy{$0["root key"] as? Int==48})
        assert(abs((zones[0]["gain"] as! Double)-(-6+20*log10(0.5)))<0.00001 && zones[0]["pan"] as! Double == -100)
        assert(zones[0]["fine tune"] as! Double==25 && zones[1]["fine tune"] as! Double==100 && zones[1]["pan"] as! Double==100)
        let stages=(native["Envelopes"] as! [[String:Any]])[0]["Stages"] as! [[String:Any]]
        assert(stages.first{$0["stage"] as? Int==1}!["time"] as! Double==0.5 && stages.first{$0["stage"] as? Int==5}!["time"] as! Double==0.25)
        let connections=native["Connections"] as! [[String:Any]]
        assert(!connections.contains{$0["source"] as? Int==268435456 && $0["destination"] as? Int==816840704})
        assert(connections.first{$0["source"] as? Int==301 && $0["destination"] as? Int==1343225856}!["scale"] as! Double==0)
        assert(prepared.plan.document.sources[0].components!.contains{$0.name=="Source sampler controls" && $0.classification == .approximated})
        let archive=root.appendingPathComponent("Ableton Sources/"+prepared.plan.document.sourceArchiveID)
        try AbletonImport.retain(report,to:archive)
        assert((try! Data(contentsOf:archive.appendingPathComponent("source.adg")))==xml)
        store.setlist.patches.append(try prepared.plan.assemble());store.choose(store.setlist.patches.count-1)
        store.save();let reopened=PerformanceStore();assert(reopened.patch.layers.prefix(4).map(\.external)==store.patch.layers.prefix(4).map(\.external))
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        func render(_ index:Int,_ velocity:Float)throws->(Double,Double,Double,Int) {
            store.panic();for i in 0..<4 {store.setGain(i,i==index ? 0.5:0)}
            // Settle graph startup and parameter ramps before measuring the
            // attack from its first sample; do not discard the attack itself.
            for _ in 0..<16 {_ = try store.audio.offlineBlock()}
            store.noteOn(60,velocity:velocity)
            var early=0.0,late=0.0,right=0.0,previous=0.0,crossings=0
            for block in 0..<100 {let b=try store.audio.offlineBlock();for f in 0..<Int(b.frameLength) {
                let l=Double(b.floatChannelData![0][f]),r=Double(b.floatChannelData![1][f]);assert(l.isFinite && r.isFinite)
                if block<8{early+=l*l+r*r};if block>=60 {late+=l*l+r*r;right+=r*r;let x=l+r;if previous<=0 && x>0{crossings+=1};previous=x}
            }}
            store.noteOff(60);return (early,late,right,crossings)
        }
        let soft=try render(0,0.4),plain=try render(1,0.4),hard=try render(0,0.8),silent=try render(3,0.8)
        assert(soft.1>0.001 && soft.2<soft.1*0.0001 && hard.1>0.001 && hard.2>hard.1*0.999,"Internal velocity zones retain distinct pan and audible playback: soft \(soft), hard \(hard), plain \(plain)")
        assert(soft.0<plain.0*0.05,"The saved 500 ms attack must suppress early energy compared with an immediate attack: soft \(soft), plain \(plain)")
        assert(Double(soft.3)>Double(plain.3)*1.9 && Double(soft.3)<Double(plain.3)*2.2,"Coarse and fine tuning must alter actual rendered pitch")
        assert(Double(hard.3)>Double(plain.3)*2.05 && Double(hard.3)<Double(plain.3)*2.25,"Per-zone detune must add to source fine tuning")
        assert(silent.1<1e-15,"A zero-volume zone must stay silent without deleting its sample reference: \(silent)")
        assert((try! Data(contentsOf:sourceFile))==originalBytes && original.kind == .sample)
        store.panic();store.stopAudio();reopened.stopAudio()
        print("PASS Ableton sampler controls: source/zone gain, pan, coarse/fine tuning, explicit ADSR and velocity depth, disabled template vibrato, invalid-source continuation, retained bytes/save/reopen and measured pitch/envelope/stereo/silence")
    }
}
