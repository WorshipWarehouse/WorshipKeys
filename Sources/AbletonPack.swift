import Foundation
import CryptoKit
import Darwin
import zlib

/// Bounded reader for the observed pl-a container. Original compressed bytes are
/// authoritative; the spool and inventory are derived, locally owned metadata.
enum AbletonPack {
    struct Failure:LocalizedError {let detail:String;var errorDescription:String? {"Ableton pack: "+detail}}
    struct Limits {
        var compressed:Int64=2_000_000_000
        var expanded:Int64=8_000_000_000
        var index:Int=32_000_000
        var member:Int64=2_000_000_000
        var records:Int=20_000
    }
    enum Kind:String,Codable {case preset,set,audio}
    struct Member:Codable,Equatable,Identifiable {
        let id,name:String
        let offset,size:UInt64
        let kind:Kind
        var sha256:String?
        var issue:String?
        var selectable:Bool {issue==nil && sha256 != nil}
        /// A correspondence hint only. FLAC bytes must be decoded before an AIFF
        /// or WAV derivative can be published under this requested reference name.
        var audioReferenceName:String {
            let lower=name.lowercased()
            if [".aif.flac",".aiff.flac",".wav.flac"].contains(where:{lower.hasSuffix($0)}) {return String(name.dropLast(5))}
            return name
        }
    }
    struct Inventory:Codable,Equatable {
        let version:Int,sourceSHA256:String,spoolSHA256:String
        let expandedBytes:Int64,indexOffset:Int64,scannedRecords:Int,ignoredRecords:Int
        let members:[Member]
        var choices:[Member] {members.filter{$0.kind != .audio}}
        var ambiguousNames:[String] {
            Dictionary(grouping:members,by:{canonical($0.name)}).filter{$0.value.count>1}.keys.sorted()
        }
        func audioCandidates(for name:String)->[Member] {
            guard safeName(name) else{return []}
            return members.filter{$0.kind == .audio && $0.selectable && canonical($0.audioReferenceName)==canonical(name)}
        }
    }
    struct Draft:Identifiable {
        let id=UUID()
        let root:URL
        let inventory:Inventory
        var original:URL {root.appendingPathComponent("source.alp")}
        var spool:URL {root.appendingPathComponent("expanded.pack")}
        fileprivate init(root:URL,inventory:Inventory){self.root=root;self.inventory=inventory}
    }
    private static func canonical(_ name:String)->String {name.precomposedStringWithCanonicalMapping.lowercased()}
    private static func safeName(_ name:String)->Bool {
        !name.isEmpty && name.utf16.count<=256 && name != "." && name != ".." &&
        !name.contains("/") && !name.contains("\\") && !name.contains(":") && !name.contains("\0")
    }
    private static func reading(_ file:URL)throws->FileHandle {
        let fd=open(file.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw Failure(detail:"Cannot open a regular staged file.")}
        var info=stat()
        guard fstat(fd,&info)==0,(info.st_mode&S_IFMT)==S_IFREG else{close(fd);throw Failure(detail:"Staged file is not regular.")}
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }
    private static func writing(_ file:URL)throws->FileHandle {
        let fd=open(file.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard fd>=0 else{throw Failure(detail:"Destination already exists or cannot be exclusively created.")}
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }
    private static func directory(_ root:URL)throws {
        let info=try root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory==true,info.isSymbolicLink != true else{throw Failure(detail:"Unsafe staging directory.")}
    }
    /// zlib sees Swift-owned input/output bytes only within each nested closure.
    /// Both C pointers are cleared before either closure returns or a task yields.
    @MainActor private static func inflateFile(_ source:URL,to target:URL,maximum:Int64,cancelled:()->Bool)async throws->(Int64,String) {
        let input=try reading(source),output=try writing(target)
        defer{try? input.close();try? output.close()}
        var stream=z_stream()
        guard inflateInit2_(&stream,31,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size))==Z_OK else{throw Failure(detail:"Cannot initialize gzip decoder.")}
        defer{inflateEnd(&stream)}
        var chunk=Data(),cursor=0,total:Int64=0,digest=SHA256(),buffer=[UInt8](repeating:0,count:65536)
        while true {
            if cancelled(){throw CancellationError()}
            if cursor==chunk.count {chunk=try input.read(upToCount:65536) ?? Data();cursor=0}
            let step=chunk.withUnsafeBytes {sourceBytes->(Int32,Int,Int) in
                buffer.withUnsafeMutableBytes {targetBytes in
                    let available=chunk.count-cursor
                    stream.next_in=available==0 ? nil:UnsafeMutablePointer(mutating:sourceBytes.bindMemory(to:Bytef.self).baseAddress!.advanced(by:cursor))
                    stream.avail_in=uInt(available)
                    stream.next_out=targetBytes.bindMemory(to:Bytef.self).baseAddress;stream.avail_out=65536
                    defer{stream.next_in=nil;stream.next_out=nil}
                    let status=inflate(&stream,Z_NO_FLUSH)
                    return (status,available-Int(stream.avail_in),65536-Int(stream.avail_out))
                }
            }
            cursor+=step.1
            guard Int64(step.2)<=maximum-total else{throw Failure(detail:"Expanded pack exceeds its byte budget.")}
            let bytes=Data(buffer.prefix(step.2));try output.write(contentsOf:bytes);digest.update(data:bytes);total+=Int64(step.2)
            if step.0==Z_STREAM_END {
                guard cursor==chunk.count,(try input.read(upToCount:1) ?? Data()).isEmpty else{throw Failure(detail:"Trailing bytes or concatenated gzip streams are unsupported.")}
                try output.synchronize();return (total,digest.finalize().map{String(format:"%02x",$0)}.joined())
            }
            guard step.0==Z_OK,step.1>0 || step.2>0 else{throw Failure(detail:"Corrupt or truncated gzip pack.")}
            await Task.yield()
        }
    }
    @MainActor private static func digestRange(_ file:FileHandle,offset:UInt64,size:UInt64,cancelled:()->Bool)async throws->String {
        try file.seek(toOffset:offset)
        var remaining=size,hash=SHA256()
        while remaining>0 {
            if cancelled(){throw CancellationError()}
            let bytes=try file.read(upToCount:Int(min(remaining,1<<20))) ?? Data()
            guard !bytes.isEmpty else{throw Failure(detail:"Truncated member payload.")}
            remaining-=UInt64(bytes.count);hash.update(data:bytes);await Task.yield()
        }
        return hash.finalize().map{String(format:"%02x",$0)}.joined()
    }
    @MainActor static func stage(_ source:URL,to root:URL,limits:Limits=Limits(),cancelled:()->Bool={false})async throws->Draft {
        guard limits.compressed>=0,limits.expanded>=16,limits.index>=16,limits.member>=4,limits.records>0,limits.compressed<=2_000_000_000,limits.expanded<=8_000_000_000,limits.index<=32_000_000,limits.member<=2_000_000_000,limits.records<=20_000 else{throw Failure(detail:"Invalid staging budgets.")}
        let fm=FileManager.default
        // A new exclusive directory owns every file below it. No existing data is
        // overwritten or removed on cancellation/failure.
        guard mkdir(root.path,S_IRWXU)==0 else{throw Failure(detail:"A new exclusive staging directory is required; existing data was retained.")}
        var complete=false;defer{if !complete{try? fm.removeItem(at:root)}}
        let original=root.appendingPathComponent("source.alp"),spool=root.appendingPathComponent("expanded.pack")
        let hash=try await ManagedImportAssets.fingerprint(source,maximum:limits.compressed,cancelled:cancelled)
        _ = try await ManagedImportAssets.copy(source,to:original,maximum:limits.compressed,cancelled:cancelled)
        guard try await ManagedImportAssets.fingerprint(original,maximum:limits.compressed,cancelled:cancelled)==hash,
              try await ManagedImportAssets.fingerprint(source,maximum:limits.compressed,cancelled:cancelled)==hash else{throw Failure(detail:"Source changed during retention.")}
        let (count,spoolHash)=try await inflateFile(original,to:spool,maximum:limits.expanded,cancelled:cancelled)
        let file=try reading(spool);defer{try? file.close()}
        guard let header=try file.read(upToCount:16),header.count==16,header.prefix(4)==Data("pl-a".utf8) else{throw Failure(detail:"Unsupported pack header.")}
        func integer(_ data:Data,_ at:Int,_ length:Int)throws->UInt64 {
            guard at>=0,length>0,length<=8,at<=data.count-length else{throw Failure(detail:"Truncated pack index field.")}
            return (0..<length).reduce(UInt64(0)){$0 | UInt64(data[at+$1]) << ($1*8)}
        }
        let start=try integer(header,4,8)
        guard start>=16,start<UInt64(count),UInt64(count)-start<=UInt64(limits.index) else{throw Failure(detail:"Invalid or excessive pack index bounds.")}
        try file.seek(toOffset:start)
        let index=try file.read(upToCount:Int(UInt64(count)-start)) ?? Data()
        guard index.count==Int(UInt64(count)-start) else{throw Failure(detail:"Truncated pack index.")}
        let marker=Data([0,11])+Data("PackageItem".utf8)
        var cursor=0,scanned=0,ignored=0,members:[Member]=[]
        while cursor<index.count,let range=index.range(of:marker,in:cursor..<index.count) {
            if cancelled(){throw CancellationError()}
            scanned+=1
            if scanned%128==0 {await Task.yield()}
            guard scanned<=limits.records else{throw Failure(detail:"Pack record limit exceeded.")}
            let position=range.upperBound;cursor=position
            guard position<=index.count-8 else{throw Failure(detail:"Truncated member header.")}
            let n=Int(try integer(index,position+4,4))
            guard n>0,n<=256,position+8+n*2+28<=index.count else{ignored+=1;continue}
            guard let name=String(data:index.subdata(in:position+8..<position+8+n*2),encoding:.utf16LittleEndian) else{ignored+=1;continue}
            let ext=URL(fileURLWithPath:name).pathExtension.lowercased(),kind:Kind
            if ext=="als" {kind = .set}
            else if ["adg","adv"].contains(ext) {kind = .preset}
            else if ["wav","aif","aiff","caf","flac"].contains(ext) {kind = .audio}
            else {ignored+=1;continue}
            let fields=position+8+n*2,offset=try integer(index,fields+12,8),size=try integer(index,fields+20,8)
            var issue:String?
            let memberHash:String?=nil
            if !safeName(name) {issue="Unsafe member name; extraction is refused."}
            else if offset<16 || offset>=start || size<4 || size>UInt64(limits.member) || size>start-offset {issue="Invalid or excessive member payload bounds; extraction is refused."}
            else {
                try file.seek(toOffset:offset);let signature=try file.read(upToCount:4) ?? Data()
                let valid:Bool
                switch ext {
                case "als","adg","adv":valid=signature.starts(with:[0x1f,0x8b])
                case "flac":valid=signature==Data("fLaC".utf8)
                case "wav":valid=signature==Data("RIFF".utf8)
                case "aif","aiff":valid=signature==Data("FORM".utf8)
                default:valid=signature==Data("caff".utf8)
                }
                if !valid {issue="Unexpected member signature; contents are retained but not admitted."}
            }
            let id=AssetDigest.sha256(Data((hash+"/\(scanned)/\(offset)/\(size)/"+name).utf8))
            members.append(Member(id:id,name:name,offset:offset,size:size,kind:kind,sha256:memberHash,issue:issue))
        }
        // Exact duplicate ranges may reference the same payload. Partial overlaps
        // are not independent files, so neither overlapping member is admitted.
        let groups=Dictionary(grouping:members.indices.filter{members[$0].issue==nil},by:{"\(members[$0].offset)/\(members[$0].size)"}).values.sorted{members[$0[0]].offset==members[$1[0]].offset ? members[$0[0]].size<members[$1[0]].size:members[$0[0]].offset<members[$1[0]].offset}
        var activeEnd:UInt64=0,active:[Int]=[]
        for group in groups {
            let member=members[group[0]],end=member.offset+member.size
            if member.offset<activeEnd {
                for i in active+group {members[i].issue="Overlapping payload ranges; extraction is refused."}
                active=[];activeEnd=max(activeEnd,end)
            } else {active=group;activeEnd=end}
        }
        // Nonoverlapping payload ranges are hashed once, including aliases. Work
        // stays bounded by the spool size rather than duplicate reference count.
        for group in groups where members[group[0]].issue==nil {
            let member=members[group[0]],hash=try await digestRange(file,offset:member.offset,size:member.size,cancelled:cancelled)
            for i in group {members[i].sha256=hash}
        }
        let inventory=Inventory(version:1,sourceSHA256:hash,spoolSHA256:spoolHash,expandedBytes:count,indexOffset:Int64(start),scannedRecords:scanned,ignoredRecords:ignored,members:members)
        guard !members.isEmpty else{throw Failure(detail:"No recognized set, preset or audio member records.")}
        if cancelled(){throw CancellationError()}
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        try encoder.encode(inventory).write(to:root.appendingPathComponent("inventory.json"),options:.withoutOverwriting)
        complete=true;return Draft(root:root,inventory:inventory)
    }
    /// Copies the exact admitted payload to an exclusive caller-owned destination.
    /// No filename extension or audio codec is changed by extraction.
    @MainActor static func extract(_ id:String,from draft:Draft,to target:URL,cancelled:()->Bool={false})async throws {
        try directory(draft.root)
        guard let member=draft.inventory.members.first(where:{$0.id==id}),member.selectable,let expected=member.sha256 else{throw Failure(detail:"Choose an admitted pack member.")}
        let input=try reading(draft.spool),output=try writing(target)
        var complete=false
        defer{try? input.close();try? output.close();if !complete{try? FileManager.default.removeItem(at:target)}}
        try input.seek(toOffset:member.offset)
        var remaining=member.size,hash=SHA256()
        while remaining>0 {
            if cancelled(){throw CancellationError()}
            let bytes=try input.read(upToCount:Int(min(remaining,1<<20))) ?? Data()
            guard !bytes.isEmpty else{throw Failure(detail:"Staged member was truncated.")}
            remaining-=UInt64(bytes.count);hash.update(data:bytes);try output.write(contentsOf:bytes);await Task.yield()
        }
        if cancelled(){throw CancellationError()}
        guard hash.finalize().map({String(format:"%02x",$0)}).joined()==expected else{throw Failure(detail:"Staged member changed; no extraction was published.")}
        try output.synchronize();complete=true
    }
}

extension AbletonPack {
    struct Reference:Codable,Equatable {
        let sourcePath,name:String
        let memberID,sourceSHA256,derivedSHA256:String?
        let audio:AbletonPackAudio.Artifact?
        let issue:String?
    }
    struct SelectionManifest:Codable,Equatable {
        var version=1
        let packSHA256,memberID,memberName,memberSHA256:String
        let references:[Reference]
    }
    /// Owns an exclusive temporary selection directory. The caller releases it
    /// after preparing managed instruments; original member bytes stay unchanged.
    struct Selection {
        let root:URL,report:AbletonImport.Report,resolution:AbletonImport.SampleResolution
        let manifest:SelectionManifest,manifestBytes:Data
        var sourceFiles:[String:String] {[report.archiveFile:report.hash,"source.alp":manifest.packSHA256,"pack-manifest.json":AssetDigest.sha256(manifestBytes)]}
    }
    @MainActor static func select(_ id:String,from draft:Draft,to root:URL,totalBytes:Int64=4_000_000_000,cancelled:()->Bool={false})async throws->Selection {
        guard totalBytes>=0,totalBytes<=4_000_000_000,let member=draft.inventory.choices.first(where:{$0.id==id}),member.selectable,member.size<=16_000_000,let selectedHash=member.sha256 else{throw Failure(detail:"Choose one available preset or set within the source limit.")}
        guard try await ManagedImportAssets.fingerprint(draft.original,maximum:2_000_000_000,cancelled:cancelled)==draft.inventory.sourceSHA256 else{throw Failure(detail:"Retained parent pack changed. Inspect the original again.")}
        guard mkdir(root.path,S_IRWXU)==0 else{throw Failure(detail:"Selection directory already exists or cannot be created.")}
        var complete=false
        defer{if !complete{try? FileManager.default.removeItem(at:root)}}
        let source=root.appendingPathComponent("selected."+URL(fileURLWithPath:member.name).pathExtension.lowercased())
        try await extract(id,from:draft,to:source,cancelled:cancelled)
        let bytes=try RecoverableSessionFile.read(source,limit:16_000_000)
        let name=String(URL(fileURLWithPath:member.name).deletingPathExtension().lastPathComponent.prefix(180))
        let report=try AbletonImport.inspect(bytes,name:name,context:draft.inventory.sourceSHA256+"/"+id)
        guard report.hash==selectedHash else{throw Failure(detail:"Selected original member changed.")}
        var resolution=AbletonImport.SampleResolution(),references:[Reference]=[],used:Int64=0
        var shared:[String:(URL,AbletonPackAudio.Artifact?,String)]=[:]
        // Resolve only sample references of recovered sources. Rack effects and
        // other opaque references remain in the original, never loaded as audio.
        let refs=report.sources.flatMap{$0.node.all("MultiSamplePart").compactMap{$0.at("SampleRef/FileRef")}}
        var seen=Set<String>()
        for ref in refs where seen.insert(ref.path).inserted {
            if cancelled(){throw CancellationError()}
            let name = AbletonImport.sampleReferenceName(ref) ?? "", candidates = draft.inventory.audioCandidates(for: name)
            var candidate:Member?,artifact:AbletonPackAudio.Artifact?,derivedHash:String?,issue:String?
            do {
                guard safeName(name) else{throw Failure(detail:"Unsafe pack sample name; source reference retained.")}
                guard candidates.count==1 else{throw Failure(detail:candidates.isEmpty ? "Missing sample: "+name:"Ambiguous pack sample: "+name+". No member was selected automatically.")}
                let audio=candidates[0];candidate=audio
                let hash=audio.sha256!,flac=audio.name.lowercased().hasSuffix(".flac"),key=hash+(flac ? "/flac":"/pcm")
                let file:URL
                if let saved=shared[key] {file=saved.0;artifact=saved.1;derivedHash=saved.2}
                else {
                    guard audio.size<=UInt64(totalBytes-used) else{throw Failure(detail:"Pack selection exceeds its total audio budget.")}
                    let input=root.appendingPathComponent(audio.id+"."+URL(fileURLWithPath:audio.name).pathExtension.lowercased())
                    try await extract(audio.id,from:draft,to:input,cancelled:cancelled);used+=Int64(audio.size)
                    if flac {
                        file=root.appendingPathComponent(audio.id+".caf")
                        artifact=try await AbletonPackAudio.decodeFLAC(input,to:file,expectedSHA256:hash,maximumBytes:min(2_000_000_000,totalBytes-used),cancelled:cancelled)
                        let size=Int64(try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max)
                        guard size<=totalBytes-used else{throw Failure(detail:"Derived pack audio exceeds the selection budget.")};used+=size
                        derivedHash=artifact!.derivedSHA256
                    } else {file=input;derivedHash=hash}
                    shared[key]=(file,artifact,derivedHash!)
                }
                resolution.files[ref.path]=file
            } catch is CancellationError {throw CancellationError()}
            catch {issue=String(error.localizedDescription.prefix(3000));resolution.issues[ref.path]=issue}
            references.append(.init(sourcePath:ref.path,name:String(name.prefix(256)),memberID:candidate?.id,sourceSHA256:candidate?.sha256,derivedSHA256:derivedHash,audio:artifact,issue:issue))
        }
        if cancelled(){throw CancellationError()}
        let manifest=SelectionManifest(packSHA256:draft.inventory.sourceSHA256,memberID:id,memberName:member.name,memberSHA256:report.hash,references:references)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let manifestBytes=try encoder.encode(manifest)
        guard manifestBytes.count<=16_000_000 else{throw Failure(detail:"Selection manifest exceeds its metadata budget.")}
        complete=true;return .init(root:root,report:report,resolution:resolution,manifest:manifest,manifestBytes:manifestBytes)
    }
    /// Only these fixed files are executable archive integrity requirements.
    /// Other contained presets/audio remain byte-for-byte inside source.alp.
    @MainActor static func verifyArchive(_ files:[String:String],at root:URL,cancelled:()->Bool={false})async throws {
        let allowed:Set<String>=["source.alp","source.adg","source.als","pack-manifest.json"]
        guard Set(files.keys).isSubset(of:allowed),files.count==3,files["source.alp"] != nil,files["pack-manifest.json"] != nil,
              (files["source.adg"] != nil) != (files["source.als"] != nil) else{throw Failure(detail:"Invalid retained pack manifest.")}
        try directory(root)
        for name in files.keys.sorted() {
            let maximum:Int64=name=="source.alp" ? 2_000_000_000:16_000_000
            guard try await ManagedImportAssets.fingerprint(root.appendingPathComponent(name),maximum:maximum,cancelled:cancelled)==files[name] else{throw Failure(detail:"Retained "+name+" changed. No performance was created.")}
        }
        if cancelled(){throw CancellationError()}
    }
    @MainActor static func retain(_ selection:Selection,from draft:Draft,to root:URL,cancelled:()->Bool={false})async throws {
        try FileManager.default.createDirectory(at:root.deletingLastPathComponent(),withIntermediateDirectories:true)
        guard mkdir(root.path,S_IRWXU)==0 else{throw Failure(detail:"Retained source directory exists; nothing overwritten.")}
        var complete=false;defer{if !complete{try? FileManager.default.removeItem(at:root)}}
        _ = try await ManagedImportAssets.copy(draft.original,to:root.appendingPathComponent("source.alp"),maximum:2_000_000_000,cancelled:cancelled)
        try selection.report.bytes.write(to:root.appendingPathComponent(selection.report.archiveFile),options:.withoutOverwriting)
        try selection.manifestBytes.write(to:root.appendingPathComponent("pack-manifest.json"),options:.withoutOverwriting)
        try await verifyArchive(selection.sourceFiles,at:root,cancelled:cancelled)
        complete=true
    }
}
