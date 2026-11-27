import Foundation
import AVFoundation

@main struct SamplerEnvelopeEditTests {
    static func main()throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!),fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let base=EXSNative.Envelope(attack:0.02,lowVelocityAttack:0.02,decay:0.3,sustain:0.7,release:0.4)
        func bank(_ id:Int)->[String:Any] {
            let offset=Double(id)
            return ["ID":id,"Zones":[["name":"untouched","waveform":10]],"Envelopes":[["ID":0,"enabled":true,"Stages":[["stage":1,"time":base.attack+offset*0.1],["stage":3,"time":base.decay+offset*0.05],["stage":4,"level":base.sustain-offset*0.05],["stage":5,"time":base.release+offset*0.2]]],["ID":1,"enabled":true,"Stages":[["stage":1,"time":0.9]]]],"Connections":[["ID":0,"source":0x20000000+id*256,"destination":0x50100000+id*256,"enabled":true],["ID":1,"source":0x20000001+id*256,"destination":0x40100000+id*256,"enabled":true]]]
        }
        let groups=(0..<2).map{NativeSamplerProgram.Group(name:"Group \($0)",layer:$0,low:0,high:127,velocityLow:1,velocityHigh:127,controller:nil)}
        let program=NativeSamplerProgram(groups:groups,notes:[],amplitudeEnvelope:base)
        let original:[String:Any]=["Instrument":["Layers":[bank(0),bank(1)]],"StageKeys.NativeSampler":try JSONEncoder().encode(program),"file-references":["Sample:10":"unchanged.wav"]]
        let override=EXSNative.Envelope(attack:0.1,lowVelocityAttack:0.25,decay:0.2,sustain:0.6,release:0.3)
        let edited=try SamplerEnvelopeEdit.prepare(original,envelope:override)
        let banks=((edited["Instrument"] as! [String:Any])["Layers"] as! [[String:Any]])
        func value(_ bank:Int,_ stage:Int,_ field:String)->Double {let env=banks[bank]["Envelopes"] as! [[String:Any]],stages=env[0]["Stages"] as! [[String:Any]];return (stages.first{($0["stage"] as? NSNumber)?.intValue==stage}![field] as! NSNumber).doubleValue}
        assert(abs(value(0,1,"time")-0.25)<1e-9 && abs(value(1,1,"time")-0.35)<1e-9)
        assert(abs(value(1,3,"time")-0.25)<1e-9 && abs(value(1,4,"level")-0.55)<1e-9 && abs(value(1,5,"time")-0.5)<1e-9)
        for i in 0..<2 {
            let before=bank(i),env=banks[i]["Envelopes"] as! [[String:Any]],prior=before["Envelopes"] as! [[String:Any]]
            assert(NSDictionary(dictionary:env[1]).isEqual(to:prior[1]) && NSArray(array:banks[i]["Zones"] as! [[String:Any]])==NSArray(array:before["Zones"] as! [[String:Any]]))
            let routes=banks[i]["Connections"] as! [[String:Any]]
            assert(routes.filter{$0["source"] as? Int==301 && $0["destination"] as? Int==0x23e00000+i*256}.count==1)
        }
        let editedBase=try SamplerEnvelopeEdit.base(edited);assert(editedBase==override)
        let unchanged=try SamplerEnvelopeEdit.prepare(original,envelope:nil)
        assert(NSDictionary(dictionary:unchanged).isEqual(to:original))
        assert(NSDictionary(dictionary:original["Instrument"] as! [String:Any]).isEqual(to:["Layers":[bank(0),bank(1)]]))
        var invalid=override;invalid.sustain=0
        do {_ = try SamplerEnvelopeEdit.prepare(original,envelope:invalid);fatalError("Out-of-range group-relative sustain silently clipped")}catch{}
        invalid=override;invalid.attack = .nan
        do {_ = try SamplerEnvelopeEdit.prepare(original,envelope:invalid);fatalError("Nonfinite envelope admitted")}catch{}
        // Real independent sampler loads: slow attack/release must be audible,
        // while both loads retain exactly the same source preset/sample bytes.
        let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!,wave=root.appendingPathComponent("Generated loop.wav")
        let pcm=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:48000)!;pcm.frameLength=48000
        for i in 0..<48000 {pcm.floatChannelData![0][i]=0.2*sin(Float(i)*2 * .pi*220/48000)}
        do {let file=try AVAudioFile(forWriting:wave,settings:format.settings);try file.write(from:pcm)}
        let sourceSampler=AVAudioUnitSampler();try sourceSampler.loadAudioFiles(at:[wave])
        var state=sourceSampler.auAudioUnit.fullStateForDocument!,instrument=state["Instrument"] as! [String:Any],native=(instrument["Layers"] as! [[String:Any]])[0],zones=native["Zones"] as! [[String:Any]]
        zones[0]["root key"]=60;zones[0]["loop enabled"]=true;zones[0]["loop start"]=0;zones[0]["loop end"]=47999;native["Zones"]=zones
        let fast=EXSNative.Envelope(attack:0.001,lowVelocityAttack:0.001,decay:0.001,sustain:1,release:0.01)
        EXSNative.applyEnvelope(fast,group:[UInt8](repeating:0,count:120),to:&native)
        instrument["Layers"]=[native];state["Instrument"]=instrument
        state["StageKeys.NativeSampler"]=try JSONEncoder().encode(NativeSamplerProgram(groups:[groups[0]],notes:[],amplitudeEnvelope:fast))
        let file=root.appendingPathComponent("Original.aupreset"),bytes=try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0);try bytes.write(to:file)
        let waveHash=try AssetDigest.sha256(wave)
        func render(_ envelope:EXSNative.Envelope?)throws->(Double,Double,Double) {
            let engine=AVAudioEngine(),sampler=AVAudioUnitSampler();engine.attach(sampler);engine.connect(sampler,to:engine.mainMixerNode,format:format)
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:480)
            try SamplerRendering.configure(sampler,offline:true,resident:true)
            _ = try SamplerAttack.load(sampler,file:file,minimum:0,envelope:envelope);engine.prepare();try engine.start();defer{engine.stop()}
            let out=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:480)!
            func energy(_ blocks:Int)throws->Double {var value=0.0;for _ in 0..<blocks {_ = try engine.renderOffline(480,to:out);for i in 0..<480 {let x=Double(out.floatChannelData![0][i]);assert(x.isFinite);value+=x*x}};return value/Double(blocks*480)}
            _ = try energy(10);sampler.startNote(60,withVelocity:100,onChannel:0)
            let early=try energy(4);_ = try energy(50);let body=try energy(10)
            sampler.stopNote(60,onChannel:0);_ = try energy(3);let tail=try energy(5)
            return (early,body,tail)
        }
        var slow=fast;slow.attack=0.2;slow.lowVelocityAttack=0.2;slow.release=0.3
        let a=try render(nil),b=try render(slow)
        assert(b.0<a.0*0.5 && (0.7...1.3).contains(b.1/a.1),"Attack edit must change onset while retaining sustained level")
        assert(b.2>a.2*10+1e-6,"Release edit must change real sampler note-off")
        assert((try! Data(contentsOf:file))==bytes && (try! AssetDigest.sha256(wave))==waveHash)
        print("PASS derived sampler envelopes: independent bank offsets, explicit velocity attack, untouched pitch envelopes/zones/source bytes, range refusal and actual native attack/release renders")
    }
}
