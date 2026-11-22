import Foundation
import AVFoundation
import AudioToolbox

@main struct AbletonPackAudioTests {
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!),fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        func fixture(_ bits:Int,_ channels:Int)throws->URL {
            let file=root.appendingPathComponent("Generated\(bits).flac")
            let common:AVAudioCommonFormat=bits==16 ? .pcmFormatInt16:.pcmFormatFloat32
            let interleaved=bits==16
            let format=AVAudioFormat(commonFormat:common,sampleRate:44100,channels:AVAudioChannelCount(channels),interleaved:interleaved)!
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:8192)!;buffer.frameLength=8192
            let scale=1<<(bits-1),modulus=1<<bits
            for frame in 0..<8192 {for channel in 0..<channels {
                let value=(frame*(channel==0 ? 2141:3137))%modulus-scale
                if bits==16 {buffer.int16ChannelData![0][frame*channels+channel]=Int16(value)}
                else {buffer.floatChannelData![channel][frame]=Float(value)/Float(scale)}
            }}
            var writer:AVAudioFile?=try AVAudioFile(forWriting:file,settings:[AVFormatIDKey:kAudioFormatFLAC,AVSampleRateKey:44100,AVNumberOfChannelsKey:channels,AVEncoderBitDepthHintKey:bits],commonFormat:common,interleaved:interleaved)
            try writer!.write(from:buffer);writer=nil;return file
        }
        let stereo=try fixture(16,2),mono=try fixture(24,1)
        var artifacts:[AbletonPackAudio.Artifact]=[]
        for file in [stereo,mono] {
            let hash=try AssetDigest.sha256(file),original=try Data(contentsOf:file),bits=file==stereo ? 16:24
            let info=try AbletonPackAudio.streamInfo(Data(original.prefix(42)))
            assert(info.bits==bits && info.frames==8192 && info.sampleRate==44100)
            for ext in ["aif","wav","caf"] {
                let target=root.appendingPathComponent("Derived\(bits)."+ext)
                let result=try await AbletonPackAudio.decodeFLAC(file,to:target,expectedSHA256:hash)
                assert(result.frames==8192 && result.sourceBits==bits && result.channels==(file==stereo ? 2:1))
                assert(result.sourceSHA256==hash && result.derivedSHA256==(try! AssetDigest.sha256(target)))
                assert(result.sourceMD5Verified==info.md5.contains{$0 != 0})
                artifacts.append(result)
                let read=try AVAudioFile(forReading:target,commonFormat:.pcmFormatFloat32,interleaved:false)
                let pcm=AVAudioPCMBuffer(pcmFormat:read.processingFormat,frameCapacity:8192)!
                try read.read(into:pcm,frameCount:8192)
                let scale=1<<(bits-1),modulus=1<<bits
                for frame in 0..<8192 {for channel in 0..<Int(read.processingFormat.channelCount) {
                    let expected=Float((frame*(channel==0 ? 2141:3137))%modulus-scale)/Float(scale)
                    assert(pcm.floatChannelData![channel][frame].bitPattern==expected.bitPattern,"Genuine FLAC and derivative must retain every generated integer sample")
                }}
                do {_ = try await AbletonPackAudio.decodeFLAC(file,to:target,expectedSHA256:hash);fatalError("Existing PCM output overwritten")}catch{}
                assert((try! AssetDigest.sha256(target))==result.derivedSHA256)
            }
            assert((try! Data(contentsOf:file))==original)
        }
        assert(Set(artifacts.prefix(3).map(\.pcmSHA256)).count==1 && Set(artifacts.suffix(3).map(\.pcmSHA256)).count==1,"Canonical PCM hashes do not depend on container byte order")
        let original=try Data(contentsOf:stereo),hash=try AssetDigest.sha256(stereo)
        let badHash=root.appendingPathComponent("Wrong hash.aif")
        do {_ = try await AbletonPackAudio.decodeFLAC(stereo,to:badHash,expectedSHA256:String(repeating:"0",count:64));fatalError("Wrong original hash admitted")}catch{}
        assert(!fm.fileExists(atPath:badHash.path))
        let limited=root.appendingPathComponent("Limited.aif")
        do {_ = try await AbletonPackAudio.decodeFLAC(stereo,to:limited,expectedSHA256:hash,maximumBytes:4096);fatalError("Output budget ignored")}catch{}
        assert(!fm.fileExists(atPath:limited.path))
        let cancelled=root.appendingPathComponent("Cancelled.aif")
        var checks=0
        do {_ = try await AbletonPackAudio.decodeFLAC(stereo,to:cancelled,expectedSHA256:hash,cancelled:{checks+=1;return checks>=7});fatalError("Decode cancellation ignored")}catch is CancellationError {}
        assert(!fm.fileExists(atPath:cancelled.path))
        for (name,bytes) in [("Truncated",Data(original.prefix(original.count/2))),("Changed checksum",{var d=original;d[26] ^= 1;return d}())] {
            let file=root.appendingPathComponent(name+".flac"),target=root.appendingPathComponent(name+".aif");try bytes.write(to:file)
            do {_ = try await AbletonPackAudio.decodeFLAC(file,to:target,expectedSHA256:AssetDigest.sha256(bytes));fatalError("Malformed/checksum-mismatched audio admitted")}catch{}
            assert(!fm.fileExists(atPath:target.path))
        }
        var unsupported=original;unsupported[20] |= 1;unsupported[21] |= 0xf0
        do {_ = try AbletonPackAudio.streamInfo(unsupported);fatalError("32-bit integer input silently quantized")}catch{}
        do {_ = try AbletonPackAudio.streamInfo(original.dropFirst(1));fatalError("Non-zero-based/truncated header admitted")}catch{}
        let sentinel=root.appendingPathComponent("Keep.aif"),link=root.appendingPathComponent("Symlink.aif");try Data("keep".utf8).write(to:sentinel);try fm.createSymbolicLink(at:link,withDestinationURL:sentinel)
        do {_ = try await AbletonPackAudio.decodeFLAC(stereo,to:link,expectedSHA256:hash);fatalError("Symlink destination followed")}catch{}
        assert((try! Data(contentsOf:sentinel))==Data("keep".utf8))
        let files=try fm.contentsOfDirectory(atPath:root.path)
        assert(!files.contains{$0.hasPrefix(".decode-")},"Only exclusive temporary directories may be cleaned up")
        let selector="<SelectorRange><Min Value=\"0\"/><Max Value=\"127\"/><CrossfadeMin Value=\"0\"/><CrossfadeMax Value=\"127\"/></SelectorRange>"
        let xml="<Ableton><AbletonDevicePreset><Device><MultiSampler><Player><MultiSampleMap><SampleParts><MultiSamplePart>"+selector+"<RootKey Value=\"60\"/><SampleRef><FileRef><Name Value=\"Derived16.aif\"/></FileRef></SampleRef><SustainLoop><Mode Value=\"0\"/></SustainLoop></MultiSamplePart></SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset></Ableton>"
        let report=try AbletonImport.inspect(Data(xml.utf8),name:"Decoded pack source")
        assert(report.sources[0].supported,"A complete neutral sample selector changes no membership")
        let restricted=try AbletonImport.inspect(Data(xml.replacingOccurrences(of:"<Max Value=\"127\"/>",with:"<Max Value=\"63\"/>").utf8),name:"Restricted selector")
        assert(!restricted.sources[0].supported)
        let store=PerformanceStore(),library=store.audio.externalRack!.libraryURL
        let prepared=try await AbletonImport.prepare(report,sampleRoot:root,library:library,archiveID:UUID().uuidString)
        assert(prepared.plan.document.definitions.count==1,"No-loop mode0 and decoded genuine AIFF must translate")
        let layer=prepared.plan.preparedLayers[report.sources[0].id]!,map=try StageKeysSampler.map(layer.external!,library:library)
        assert(map.zones.count==1 && !map.zones[0].looped,"No-loop source must not acquire a loop")
        store.setlist.patches.append(try prepared.plan.assemble());store.choose(store.setlist.patches.count-1)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start();store.noteOn(60,velocity:0.8)
        var energy=0.0
        for _ in 0..<24 {let b=try store.audio.offlineBlock();for c in 0..<2 {for f in 0..<Int(b.frameLength) {let sample=Double(b.floatChannelData![c][f]);assert(sample.isFinite);energy+=sample*sample}}}
        assert(energy>0.001);store.panic();store.stopAudio()
        print("PASS pack audio: genuine16/24-bit FLAC, exact mono/stereo PCM in AIFF/WAV/CAF, original/checksum/frame/hash verification, refusal/cancellation/atomic cleanup, neutral selectors, no-loop mode0 and native decoded-sample audio")
    }
}
