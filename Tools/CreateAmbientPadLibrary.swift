// Optional local library generator; never compiled into the app or bundled audio.
// Harmonic archetype formulas and phase seeding adapted from Psalm Stage pad.rs
// 79b73533213d24a9106de2261931d5de88cbe0e2, Copyright (c) 2026 Dr. Dayo Adetoye.
// BSD-3-Clause: see Licenses/Psalm-Stage-BSD-3-Clause.txt. No source audio is used.
import Foundation
import AVFoundation

@main struct CreateAmbientPadLibrary {
    @MainActor static func main()throws {
        guard CommandLine.arguments.count==2 else{fatalError("Usage: CreateAmbientPadLibrary <new-output-directory>")}
        let destination=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        guard !FileManager.default.fileExists(atPath:destination.path) else{fatalError("Output already exists; refusing to replace a library")}
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        let rate=48000.0,frames=384000,tau=2*Double.pi
        let names=["Ambient Foundation","Luminous Fifths","Slow Motion","String Horizon","Organ Atmosphere"]
        let ratios=[1.0,pow(2.0,7.0/12),2.0,0.5,4.0],weights=[0.34,0.24,0.20,0.14,0.08]
        let format=AVAudioFormat(standardFormatWithSampleRate:rate,channels:2)!
        var metrics:[[String:Any]]=[]
        func waveform(_ style:Int,_ phase:Double,_ motion:Double)->Double {
            let angle=tau*phase,s=sin(angle)
            switch style {
            case 0:let triangle=1-4*abs(phase-0.5);return tanh((s*0.72+triangle*0.28+0.10*sin(2*angle))*1.15)
            case 1:let saw=2*phase-1;return tanh(s*0.50+(saw-0.35*sin(3*angle))*0.35+0.22*sin(2*angle))
            case 2:let amount=0.35+0.30*sin(tau*motion);return sin(angle+amount*sin(2*angle))*0.78+0.22*sin(3*angle)
            case 3:return tanh(s*0.66+0.22*sin(3*angle)+0.09*sin(5*angle)+0.14*sin(2*angle))
            default:return s*0.46+sin(2*angle)*0.30+sin(3*angle)*0.16+sin(4*angle)*0.10
            }
        }
        for (style,name) in names.enumerated() {
            let folder=destination.appendingPathComponent(name,isDirectory:true);try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            var files:[URL]=[]
            for note in 36...47 {
                let fundamental=440*pow(2.0,Double(note-69)/12),pcm=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(frames))!;pcm.frameLength=AVAudioFrameCount(frames)
                for channel in 0..<2 {
                    let samples=pcm.floatChannelData![channel]
                    for frame in 0..<frames {
                        let t=Double(frame)/Double(frames)
                        var sample=0.0
                        for voice in 0..<5 {
                            // Integer loop cycles keep every partial periodic at
                            // the exact loop boundary, including stereo width.
                            let cycles=(fundamental*ratios[voice]*8).rounded()+Double(channel==0 ? -1:1)
                            let raw=t*cycles+Double(voice)*0.137+(channel==0 ? 0.17:0.52)
                            let phase=raw-floor(raw),motion=t+Double(voice)*0.29
                            sample+=waveform(style,phase,motion)*weights[voice]*(0.96+0.04*sin(tau*(t+Double(voice)*0.23)))
                        }
                        samples[frame]=Float(sample)
                    }
                    let mean=(0..<frames).reduce(0.0){$0+Double(samples[$1])}/Double(frames)
                    for frame in 0..<frames {samples[frame]-=Float(mean)}
                }
                var peak:Float=0
                for c in 0..<2 {for n in 0..<frames {peak=max(peak,abs(pcm.floatChannelData![c][n]))}}
                guard peak.isFinite,peak>0.01 else{fatalError("Invalid generated audio")}
                let scale=0.24/peak
                var sum=0.0,seam:Float=0
                for c in 0..<2 {for n in 0..<frames {let v=pcm.floatChannelData![c][n]*scale;guard v.isFinite else{fatalError("Nonfinite audio")};pcm.floatChannelData![c][n]=v;sum+=Double(v*v)};seam=max(seam,abs(pcm.floatChannelData![c][0]-pcm.floatChannelData![c][frames-1]))}
                guard seam<0.04,sum>1 else{fatalError("Unsafe loop boundary")}
                let file=folder.appendingPathComponent("Key-\(note).wav")
                let settings:[String:Any]=[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:rate,AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false,AVLinearPCMIsBigEndianKey:false]
                let output=try AVAudioFile(forWriting:file,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false);try output.write(from:pcm);files.append(file)
                metrics.append(["style":name,"note":note,"peak":0.24,"rms":sqrt(sum/Double(frames*2)),"seamStep":seam])
            }
            let sampler=AVAudioUnitSampler();try sampler.loadAudioFiles(at:files)
            var state=sampler.auAudioUnit.fullStateForDocument!,instrument=state["Instrument"] as! [String:Any],layers=instrument["Layers"] as! [[String:Any]]
            let refs=state["file-references"] as! [String:String]
            for i in layers.indices {
                var zones=layers[i]["Zones"] as! [[String:Any]]
                for j in zones.indices {
                    let wave=(zones[j]["waveform"] as! NSNumber).intValue
                    let name=URL(fileURLWithPath:refs["Sample:\(wave)"]!).deletingPathExtension().lastPathComponent
                    let note=Int(name.dropFirst(4))!
                    zones[j]["min key"]=note;zones[j]["max key"]=note;zones[j]["root key"]=note;zones[j]["min velocity"]=1;zones[j]["max velocity"]=127;zones[j]["min vel"]=1;zones[j]["max vel"]=127
                    zones[j]["loop enabled"]=true;zones[j]["loop start"]=0;zones[j]["loop end"]=frames-1
                }
                layers[i]["Zones"]=zones
                var envelopes=layers[i]["Envelopes"] as! [[String:Any]]
                let bankID=layers[i]["ID"] as! Int,connections=layers[i]["Connections"] as! [[String:Any]]
                var edited=0
                for e in envelopes.indices {
                    let eid=envelopes[e]["ID"] as! Int
                    guard connections.contains(where:{$0["source"] as? Int==0x20000000+bankID*256+eid && (($0["destination"] as? Int ?? 0)&0xfff00000)==0x50100000}) else{continue}
                    var stages=envelopes[e]["Stages"] as! [[String:Any]]
                    for n in stages.indices {
                        switch stages[n]["stage"] as? Int {case 1:stages[n]["time"]=1.5;case 3:stages[n]["time"]=0.1;case 4:stages[n]["level"]=1.0;case 5:stages[n]["time"]=3.0;default:break}
                    }
                    envelopes[e]["Stages"]=stages;edited+=1
                }
                guard edited==1 else{fatalError("Unknown sampler envelope; refusing an unverified pad preset")}
                layers[i]["Envelopes"]=envelopes
            }
            instrument["Layers"]=layers;instrument["name"]=name;state["Instrument"]=instrument
            try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0).write(to:folder.appendingPathComponent(name+".aupreset"),options:.atomic)
            print("Created \(name)")
        }
        let notice="""
BSD 3-Clause License

Copyright (c) 2026, Dr. Dayo Adetoye

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.


"""
        try Data(notice.utf8).write(to:destination.appendingPathComponent("Psalm-Stage-BSD-3-Clause.txt"))
        try JSONSerialization.data(withJSONObject:metrics,options:[.prettyPrinted,.sortedKeys]).write(to:destination.appendingPathComponent("Audio Measurements.json"))
        try Data("Locally generated optional tonic instruments. Open fifths, 5 blended voices, 12 keys (MIDI 36–47), stereo 48 kHz/16-bit, 8-second periodic loops, 1.5-second attack/3-second release. Source formulas adapted from Psalm Stage, BSD-3-Clause; see the accompanying license. Import each .aupreset into Tonic Pad Settings. Keep its WAV files beside it. These are original generated waveforms, not Nord/Sunday Sounds assets.\n".utf8).write(to:destination.appendingPathComponent("README.txt"))
    }
}
