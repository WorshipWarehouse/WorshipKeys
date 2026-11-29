import Foundation
import AVFoundation
import AudioToolbox
import Darwin
import zlib

@main struct AbletonPackWorkflowTests {
    static func pack(_ entries:[(String,Data)],to file:URL)throws->Data {
        func number(_ value:UInt64,_ count:Int)->Data {Data((0..<count).map{UInt8(truncatingIfNeeded:value >> ($0*8))})}
        var bytes=Data("pl-a".utf8)+Data(repeating:0,count:12),ranges:[(Int,Int)]=[]
        for (_,data) in entries {ranges.append((bytes.count,data.count));bytes.append(data)}
        bytes.replaceSubrange(4..<12,with:number(UInt64(bytes.count),8))
        for (i,entry) in entries.enumerated() {
            bytes.append(Data([0,11])+Data("PackageItem".utf8)+number(0,4)+number(UInt64(entry.0.utf16.count),4))
            bytes.append(entry.0.data(using:.utf16LittleEndian)!);bytes.append(Data(repeating:0,count:12));bytes.append(number(UInt64(ranges[i].0),8)+number(UInt64(ranges[i].1),8))
        }
        let output=gzopen(file.path,"wb")!
        let written=bytes.withUnsafeBytes{gzwrite(output,$0.baseAddress,UInt32($0.count))};assert(written==bytes.count);assert(gzclose(output)==Z_OK)
        return try Data(contentsOf:file)
    }
    static func gzip(_ bytes:Data,in root:URL)throws->Data {
        let file=root.appendingPathComponent(UUID().uuidString+".gz");defer{try? FileManager.default.removeItem(at:file)}
        let output=gzopen(file.path,"wb")!
        let count=bytes.withUnsafeBytes{gzwrite(output,$0.baseAddress,UInt32($0.count))};assert(count==bytes.count);assert(gzclose(output)==Z_OK)
        return try Data(contentsOf:file)
    }
    @MainActor static func main()async throws {
        let fm=FileManager.default,root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        _ = TestFixtures.sound()
        let wave=try Data(contentsOf:root.appendingPathComponent("Generated Fixture 0.wav"))
        func branch(_ title:String,_ sample:String,_ low:Int,_ high:Int)->String {
            "<InstrumentBranchPreset><Name Value=\"\(title)\"/><ZoneSettings><KeyRange><Min Value=\"\(low)\"/><Max Value=\"\(high)\"/></KeyRange></ZoneSettings><DevicePresets><AbletonDevicePreset><Device><MultiSampler><Player><MultiSampleMap><SampleParts><MultiSamplePart><RootKey Value=\"60\"/><SampleRef><FileRef><Name Value=\"\(sample)\"/></FileRef></SampleRef></MultiSamplePart></SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset></DevicePresets></InstrumentBranchPreset>"
        }
        let xml=Data(("<Ableton><GroupDevicePreset><Device><InstrumentGroupDevice/></Device><BranchPresets>"+branch("Lower","Wave.wav",0,59)+branch("Upper","Wave.wav",60,127)+branch("Missing","Absent.wav",0,127)+"</BranchPresets></GroupDevicePreset></Ableton>").utf8)
        let preset=try gzip(xml,in:root)
        let file=root.appendingPathComponent("Generated.alp"),original=try pack([("First.adg",preset),("Alternative.adg",preset),("Wave.wav",wave)],to:file)
        let store=PerformanceStore(),before=store.setlist.patches.count
        func wait()async throws {for _ in 0..<4000 where store.libraryImportBusy {try await Task.sleep(nanoseconds:5_000_000)};assert(!store.libraryImportBusy,"Bounded pack transaction did not finish")}
        store.inspectAbletonPack(file);try await wait()
        guard let draft=store.abletonPackPreview else{fatalError(store.libraryImportProgress ?? "No pack preview")}
        defer{store.discardAbletonPack()}
        assert(draft.inventory.choices.count==2 && store.setlist.patches.count==before && store.abletonDeconstruction==nil)
        let first=draft.inventory.choices[0]
        store.prepareAbletonPack(first.id);try await wait()
        guard let plan=store.abletonDeconstruction else{fatalError(store.libraryImportProgress ?? "No reviewed pack plan")}
        let sources=plan.document.sources.filter{$0.role == .instrument}
        assert(sources.map(\.name)==["Wave","Wave","Absent"] && plan.document.definitions.count==2,"Only the chosen preset is deconstructed")
        assert(sources[2].components!.contains{$0.classification == .missingAssets})
        assert(store.setlist.patches.count==before && plan.document.sourceFiles.count==3)
        let archive=root.appendingPathComponent("Ableton Sources/"+plan.document.sourceArchiveID),parent=archive.appendingPathComponent("source.alp"),child=archive.appendingPathComponent("source.adg"),manifestURL=archive.appendingPathComponent("pack-manifest.json")
        let manifestBytes=try Data(contentsOf:manifestURL),manifest=try JSONDecoder().decode(AbletonPack.SelectionManifest.self,from:manifestBytes)
        assert((try! Data(contentsOf:parent))==original && (try! Data(contentsOf:child))==preset)
        assert(manifest.packSHA256==AssetDigest.sha256(original) && manifest.memberID==first.id && manifest.references.count==3)
        assert(manifest.references[2].issue?.contains("Missing sample:")==true)
        let library=root.appendingPathComponent("sound-library.json"),catalog=try Data(contentsOf:library),managed=store.audio.externalRack!.libraryURL
        let assets=Set(try fm.contentsOfDirectory(atPath:managed.path))
        store.prepareAbletonPack(first.id);try await wait()
        assert((try! Data(contentsOf:library))==catalog && Set(try! fm.contentsOfDirectory(atPath:managed.path))==assets)
        assert(store.abletonDeconstruction!.document.sourceArchiveID==plan.document.sourceArchiveID,"Duplicate pack review reuses verified archive and managed instruments")
        for (url,bytes) in [(parent,original),(child,preset),(manifestURL,manifestBytes)] {
            try Data("changed".utf8).write(to:url);store.assembleAbletonStrips();try await wait()
            assert(store.setlist.patches.count==before,"Every retained source file is checked before performance creation")
            try bytes.write(to:url)
        }
        store.assembleAbletonStrips();try await wait()
        assert(store.setlist.patches.count==before+1 && store.patch.layers.prefix(3).map(\.name)==["Wave","Wave","Absent"])
        assert(store.patch.layers[0].low==0 && store.patch.layers[0].high==59 && store.patch.layers[1].low==60 && store.patch.layers[1].high==127)
        let otherGain=store.patch.layers[1].gain;store.setGain(0,0.2);assert(store.patch.layers[1].gain==otherGain)
        store.save()
        let saved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        assert(saved.patches.last!.deconstruction==store.patch.deconstruction && saved.patches.last!.layers[0].gain==0.2)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        for key in [48,72] {
            store.noteOn(key,velocity:0.8);var energy=0.0
            for _ in 0..<24 {let buffer=try store.audio.offlineBlock();for c in 0..<2 {for f in 0..<Int(buffer.frameLength) {let x=Double(buffer.floatChannelData![c][f]);assert(x.isFinite);energy+=x*x}}}
            assert(energy>0.00001,"Both selected instrument strips must render through the native engine");store.panic()
        }
        store.stopAudio()
        let single = root.appendingPathComponent("Automatic.alp")
        _ = try pack([("Automatic.adg",preset),("Wave.wav",wave)],to:single)
        setenv("STAGEKEYS_DATA_DIR",root.appendingPathComponent("automatic-ableton").path,1)
        let automatic = PerformanceStore()
        let automaticCount = automatic.setlist.patches.count
        automatic.inspectAbletonPack(single,createPatch:true)
        for _ in 0..<1500 {
            if !automatic.libraryImportBusy && automatic.setlist.patches.count == automaticCount + 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        assert(!automatic.libraryImportBusy && automatic.setlist.patches.count == automaticCount + 1, automatic.libraryImportProgress ?? "Automatic pack did not add a patch")
        assert(automatic.patch.layers.filter(\.loaded).count == 2 && automatic.message == nil)
        setenv("STAGEKEYS_DATA_DIR",root.appendingPathComponent("automatic-batch-ableton").path,1)
        let batch = PerformanceStore()
        let prior = batch.patch.id
        let batchCount = batch.setlist.patches.count
        batch.importSelectedSources([file], as: .ableton)
        for _ in 0..<2000 where batch.isImportingSources { try await Task.sleep(nanoseconds: 10_000_000) }
        let alternatives = Array(batch.setlist.patches.dropFirst(batchCount))
        assert(!batch.isImportingSources && alternatives.count == 2, batch.libraryImportProgress ?? "Pack batch did not complete")
        assert(alternatives.allSatisfy { $0.layers.filter(\.loaded).count == 2 })
        assert(batch.patch.id == prior, "Automatic import must not interrupt the current patch")
        setenv("STAGEKEYS_DATA_DIR",root.path,1)
        // Same selected XML in a different parent pack must never reuse these sounds.
        var changed=wave;changed[changed.count-1] ^= 1
        let otherFile=root.appendingPathComponent("Other.alp");_ = try pack([("First.adg",preset),("Wave.wav",changed)],to:otherFile)
        let other=try await AbletonPack.stage(otherFile,to:root.appendingPathComponent("Other stage"))
        let selection=try await AbletonPack.select(other.inventory.choices[0].id,from:other,to:root.appendingPathComponent("Other selection"))
        assert(selection.report.sources[0].id != sources[0].id && selection.report.hash==AssetDigest.sha256(preset),"Parent identity salts IDs without changing original member hashes")
        // Duplicate basenames stay unresolved while other missing sources remain inspectable.
        let ambiguousFile=root.appendingPathComponent("Ambiguous.alp");_ = try pack([("First.adg",preset),("Wave.wav",wave),("wave.wav",changed)],to:ambiguousFile)
        let ambiguous=try await AbletonPack.stage(ambiguousFile,to:root.appendingPathComponent("Ambiguous stage"))
        let ambiguousSelection=try await AbletonPack.select(ambiguous.inventory.choices[0].id,from:ambiguous,to:root.appendingPathComponent("Ambiguous selection"))
        assert(ambiguousSelection.resolution.files.isEmpty && ambiguousSelection.manifest.references.prefix(2).allSatisfy{$0.issue?.contains("Ambiguous")==true})
        let cancelled=root.appendingPathComponent("Cancelled selection");var checks=0
        do {_ = try await AbletonPack.select(first.id,from:draft,to:cancelled,cancelled:{checks+=1;return fm.fileExists(atPath:cancelled.path) && checks>3});fatalError("Cancelled selection admitted")}catch is CancellationError {}
        assert(!fm.fileExists(atPath:cancelled.path))
        let cancelledArchive=root.appendingPathComponent("Cancelled archive")
        do {try await AbletonPack.retain(selection,from:other,to:cancelledArchive,cancelled:{((try? cancelledArchive.appendingPathComponent("source.alp").resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)>0});fatalError("Cancelled parent archive copy admitted")}catch is CancellationError {}
        assert(!fm.fileExists(atPath:cancelledArchive.path))
        let keep=root.appendingPathComponent("Existing archive");try fm.createDirectory(at:keep,withIntermediateDirectories:false)
        let sentinel=keep.appendingPathComponent("keep");try Data("keep".utf8).write(to:sentinel)
        do {try await AbletonPack.retain(selection,from:other,to:keep);fatalError("Existing archive overwritten")}catch{}
        assert((try! Data(contentsOf:sentinel))==Data("keep".utf8))
        do {_ = try await AbletonPack.select(first.id,from:draft,to:selection.root);fatalError("Existing selection overwritten")}catch{}
        // Refused catalog commit removes only the newly owned pack archive/assets.
        let archiveNames=Set(try fm.contentsOfDirectory(atPath:archive.deletingLastPathComponent().path)),assetNames=Set(try fm.contentsOfDirectory(atPath:managed.path)),beforeFailure=try Data(contentsOf:library)
        store.discardAbletonPack();store.inspectAbletonPack(otherFile);try await wait()
        var lock:Int32 = -1
        store.debugAbletonBeforeCommit={lock=open(library.appendingPathExtension("lock").path,O_RDWR);assert(lock>=0 && flock(lock,LOCK_EX|LOCK_NB)==0)}
        store.prepareAbletonPack(store.abletonPackPreview!.inventory.choices[0].id);try await wait();store.debugAbletonBeforeCommit=nil
        assert(flock(lock,LOCK_UN)==0);close(lock)
        assert(store.abletonDeconstruction==nil && (try! Data(contentsOf:library))==beforeFailure)
        assert(Set(try! fm.contentsOfDirectory(atPath:managed.path))==assetNames && Set(try! fm.contentsOfDirectory(atPath:archive.deletingLastPathComponent().path))==archiveNames)
        // Genuine FLAC in a pack is decoded, manifested and accepted by sampler preparation.
        let sourceAudio=try AVAudioFile(forReading:root.appendingPathComponent("Generated Fixture 0.wav"),commonFormat:.pcmFormatFloat32,interleaved:false)
        let pcm=AVAudioPCMBuffer(pcmFormat:sourceAudio.processingFormat,frameCapacity:AVAudioFrameCount(sourceAudio.length))!;try sourceAudio.read(into:pcm)
        let flac=root.appendingPathComponent("Generated.flac")
        var writer:AVAudioFile?=try AVAudioFile(forWriting:flac,settings:[AVFormatIDKey:kAudioFormatFLAC,AVSampleRateKey:pcm.format.sampleRate,AVNumberOfChannelsKey:Int(pcm.format.channelCount),AVEncoderBitDepthHintKey:24],commonFormat:.pcmFormatFloat32,interleaved:false)
        try writer!.write(from:pcm);writer=nil
        let flacXML=Data(String(decoding:xml,as:UTF8.self).replacingOccurrences(of:"Wave.wav",with:"Wave.aif").utf8),flacFile=root.appendingPathComponent("Encoded.alp")
        _ = try pack([("Encoded.adg",try gzip(flacXML,in:root)),("Wave.aif.flac",try Data(contentsOf:flac))],to:flacFile)
        store.inspectAbletonPack(flacFile);try await wait();store.prepareAbletonPack(store.abletonPackPreview!.inventory.choices[0].id);try await wait()
        guard let flacPlan=store.abletonDeconstruction else{fatalError(store.libraryImportProgress ?? "No FLAC pack plan")}
        assert(flacPlan.document.definitions.count==2)
        let flacManifest=try JSONDecoder().decode(AbletonPack.SelectionManifest.self,from:Data(contentsOf:root.appendingPathComponent("Ableton Sources/"+flacPlan.document.sourceArchiveID+"/pack-manifest.json")))
        assert(flacManifest.references.prefix(2).allSatisfy{$0.audio?.sourceMD5Verified==true && $0.derivedSHA256 != $0.sourceSHA256})
        assert((try! Data(contentsOf:file))==original)
        store.panic();store.stopAudio()
        print("PASS pack workflow: explicit alternative, independent strips/native split audio, missing/ambiguous reports, retained parent/member/manifest integrity, duplicate reuse, parent-sensitive identity, save/reopen/independent gain, cancellation/exclusive cleanup, catalog rollback and genuine FLAC-to-sampler preparation")
    }
}
