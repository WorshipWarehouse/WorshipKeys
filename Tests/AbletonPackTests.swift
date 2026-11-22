import Foundation
import zlib

@main struct AbletonPackTests {
    struct Item {let name:String,data:Data;var alias:Int?=nil;var offset:UInt64?=nil;var size:UInt64?=nil}
    static func rawPack(_ items:[Item])->Data {
        func number(_ x:UInt64,_ n:Int)->Data {Data((0..<n).map{UInt8(truncatingIfNeeded:x >> ($0*8))})}
        var raw=Data("pl-a".utf8)+Data(repeating:0,count:12),ranges:[(UInt64,UInt64)]=[]
        for item in items {
            if let alias=item.alias {ranges.append(ranges[alias])}
            else {ranges.append((UInt64(raw.count),UInt64(item.data.count)));raw.append(item.data)}
        }
        let index=UInt64(raw.count);raw.replaceSubrange(4..<12,with:number(index,8))
        for (i,item) in items.enumerated() {
            raw.append(Data([0,11])+Data("PackageItem".utf8)+number(0,4)+number(UInt64(item.name.utf16.count),4))
            raw.append(item.name.data(using:.utf16LittleEndian)!);raw.append(Data(repeating:0,count:12))
            raw.append(number(item.offset ?? ranges[i].0,8)+number(item.size ?? ranges[i].1,8))
        }
        return raw
    }
    static func gzip(_ data:Data,in root:URL)throws->Data {
        let path=root.appendingPathComponent(UUID().uuidString+".gz")
        defer{try? FileManager.default.removeItem(at:path)}
        guard let file=gzopen(path.path,"wb") else{throw AbletonPack.Failure(detail:"Generated gzip could not be created.")}
        let count=data.withUnsafeBytes{gzwrite(file,$0.baseAddress,UInt32($0.count))}
        guard count==data.count,gzclose(file)==Z_OK else{throw AbletonPack.Failure(detail:"Generated gzip write failed.")}
        return try Data(contentsOf:path)
    }
    @MainActor static func main()async throws {
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!),fm=FileManager.default
        _ = TestFixtures.sound()
        let wave=try Data(contentsOf:root.appendingPathComponent("Generated Fixture 0.wav"))
        let xml=Data("<Ableton><AbletonDevicePreset><Device><MultiSampler><Player><MultiSampleMap><SampleParts><MultiSamplePart><RootKey Value=\"60\"/><SampleRef><FileRef><Name Value=\"Wave.wav\"/></FileRef></SampleRef></MultiSamplePart></SampleParts></MultiSampleMap></Player></MultiSampler></Device></AbletonDevicePreset></Ableton>".utf8)
        let preset=try gzip(xml,in:root)
        let items=[Item(name:"Keys.adg",data:preset),Item(name:"Wave.wav",data:wave),Item(name:"Unknown.txt",data:Data("opaque metadata".utf8)),Item(name:"Encoded.aif.flac",data:Data("fLaC synthetic signature only".utf8)),Item(name:"Alias.adg",data:Data(),alias:0)]
        let bytes=try gzip(rawPack(items),in:root),source=root.appendingPathComponent("Generated.alp");try bytes.write(to:source)
        let stage=root.appendingPathComponent("Staged")
        let draft=try await AbletonPack.stage(source,to:stage)
        assert(draft.inventory.members.count==4 && draft.inventory.choices.count==2 && draft.inventory.ignoredRecords==1)
        assert(draft.inventory.members.allSatisfy(\.selectable))
        assert(draft.inventory.members[0].sha256==draft.inventory.members[3].sha256,"Exact range aliases may share one payload")
        assert(draft.inventory.audioCandidates(for:"Encoded.aif").first?.name=="Encoded.aif.flac","A correspondence hint is not a codec conversion")
        assert((try! Data(contentsOf:draft.original))==bytes)
        let duplicate=try await AbletonPack.stage(source,to:root.appendingPathComponent("Repeated"))
        assert(duplicate.inventory==draft.inventory,"Member identities and hashes are stable across staged copies")
        do {_ = try await AbletonPack.stage(source,to:stage);fatalError("Existing staging directory overwritten")}catch{}
        assert((try! Data(contentsOf:draft.original))==bytes)
        let derived=root.appendingPathComponent("Derived");try fm.createDirectory(at:derived,withIntermediateDirectories:false)
        let selected=draft.inventory.choices.first!,selectedURL=derived.appendingPathComponent("Keys.adg")
        try await AbletonPack.extract(selected.id,from:draft,to:selectedURL)
        assert((try! Data(contentsOf:selectedURL))==preset)
        do {try await AbletonPack.extract(selected.id,from:draft,to:selectedURL);fatalError("Existing extraction overwritten")}catch{}
        let audio=draft.inventory.audioCandidates(for:"Wave.wav")[0]
        try await AbletonPack.extract(audio.id,from:draft,to:derived.appendingPathComponent("Wave.wav"))
        let corrupt=root.appendingPathComponent("Corrupt output")
        let handle=try FileHandle(forUpdating:draft.spool);try handle.seek(toOffset:audio.offset+UInt64(wave.count-1));try handle.write(contentsOf:Data([wave.last! ^ 1]));try handle.close()
        do {try await AbletonPack.extract(audio.id,from:draft,to:corrupt);fatalError("Changed staged payload admitted")}catch{}
        assert(!fm.fileExists(atPath:corrupt.path))
        let cancelled=root.appendingPathComponent("Cancelled output")
        do {try await AbletonPack.extract(audio.id,from:duplicate,to:cancelled,cancelled:{fm.fileExists(atPath:cancelled.path)});fatalError("Extraction cancellation ignored")}catch is CancellationError {}
        assert(!fm.fileExists(atPath:cancelled.path))
        let cancelledStage=root.appendingPathComponent("Cancelled stage")
        do {_ = try await AbletonPack.stage(source,to:cancelledStage,cancelled:{(try? cancelledStage.appendingPathComponent("expanded.pack").resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0 > 0});fatalError("Partial spool cancellation ignored")}catch is CancellationError {}
        assert(!fm.fileExists(atPath:cancelledStage.path))
        for (label,limits) in [("Compressed",AbletonPack.Limits(compressed:1)),("Expanded",.init(expanded:16)),("Index",.init(index:16)),("Records",.init(records:1))] {
            let target=root.appendingPathComponent(label)
            do {_ = try await AbletonPack.stage(source,to:target,limits:limits);fatalError("Staging budget ignored: \(label)")}catch{}
            assert(!fm.fileExists(atPath:target.path))
        }
        // Different content under equivalent names remains ambiguous, not a first match.
        var other=wave;other[other.count-1] ^= 1
        let unsafeItems=[Item(name:"Duplicate.wav",data:wave),Item(name:"duplicate.wav",data:other),Item(name:"../Escape.wav",data:wave),Item(name:"Bad.wav",data:wave,offset:UInt64.max),Item(name:"Wrong.adg",data:wave)]
        let unsafeSource=root.appendingPathComponent("Unsafe.alp");try gzip(rawPack(unsafeItems),in:root).write(to:unsafeSource)
        let unsafe=try await AbletonPack.stage(unsafeSource,to:root.appendingPathComponent("Issues"))
        assert(unsafe.inventory.ambiguousNames==["duplicate.wav"] && unsafe.inventory.audioCandidates(for:"DUPLICATE.WAV").count==2)
        assert(unsafe.inventory.members.suffix(3).allSatisfy{!$0.selectable && $0.issue != nil})
        do {try await AbletonPack.extract(unsafe.inventory.members[2].id,from:unsafe,to:root.appendingPathComponent("Escape.wav"));fatalError("Unsafe member extracted")}catch{}
        let overlapping=[Item(name:"Full.wav",data:wave),Item(name:"Partial.wav",data:Data("RIFF".utf8),offset:16,size:8)]
        let overlapSource=root.appendingPathComponent("Overlap.alp");try gzip(rawPack(overlapping),in:root).write(to:overlapSource)
        let overlap=try await AbletonPack.stage(overlapSource,to:root.appendingPathComponent("Overlap"))
        assert(overlap.inventory.members.allSatisfy{!$0.selectable && $0.issue?.contains("Overlapping")==true})
        for (i,invalid) in [Data(bytes.dropLast(8)),bytes+bytes,bytes+Data([0]),Data("not gzip".utf8)].enumerated() {
            let input=root.appendingPathComponent("Invalid\(i).alp"),target=root.appendingPathComponent("Invalid stage\(i)");try invalid.write(to:input)
            do {_ = try await AbletonPack.stage(input,to:target);fatalError("Corrupt/concatenated/trailing gzip admitted")}catch{}
            assert(!fm.fileExists(atPath:target.path))
        }
        let sentinel=root.appendingPathComponent("Sentinel"),link=root.appendingPathComponent("Link output");try Data("keep".utf8).write(to:sentinel);try fm.createSymbolicLink(at:link,withDestinationURL:sentinel)
        do {try await AbletonPack.extract(selected.id,from:duplicate,to:link);fatalError("Symlink destination followed")}catch{}
        assert((try! Data(contentsOf:sentinel))==Data("keep".utf8))
        // Extracted original preset/sample bytes work with the actual existing sampler.
        let store=PerformanceStore(),report=try AbletonImport.inspect(Data(contentsOf:selectedURL),name:"Generated pack member")
        let prepared=try await AbletonImport.prepare(report,sampleRoot:derived,library:store.audio.externalRack!.libraryURL,archiveID:UUID().uuidString)
        store.setlist.patches.append(try prepared.plan.assemble());store.choose(store.setlist.patches.count-1)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start();store.noteOn(60,velocity:0.8)
        var energy=0.0
        for _ in 0..<32 {let buffer=try store.audio.offlineBlock();for c in 0..<2 {for f in 0..<Int(buffer.frameLength) {let sample=Double(buffer.floatChannelData![c][f]);assert(sample.isFinite);energy+=sample*sample}}}
        assert(energy>0.001);store.panic();store.stopAudio()
        assert((try! Data(contentsOf:source))==bytes)
        print("PASS pack inventory/extraction: bounded single-stream gzip, stable original/member hashes, aliases/ambiguity, issue records, overlap/path/signature refusal, budgets, cancellation, exclusive writes, tamper cleanup and generated extracted-preset audio")
    }
}
