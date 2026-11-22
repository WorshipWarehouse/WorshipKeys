import Foundation

/// Concert hierarchy is an ordered collection of performance alternatives.
/// Select one node and inherit its parent channels, never layer all child patches.
enum MainStageConcert {
    struct Entry:Codable,Equatable,Identifiable {
        let id,path,name:String
        let ancestors:[String]
        let children:[String]
        let metadataSHA256:String?
        let channelCount:Int
        let issue:String?
    }
    struct Inventory:Codable,Equatable {
        let name:String,documentSHA256:String
        let entries:[Entry]
        var performances:[Entry] {entries.filter{$0.children.isEmpty && $0.issue==nil}}
    }
    struct Manifest:Codable {
        let version:Int,inventory:Inventory,selection:String
        let files:[String:String]
        let channelOrigins:[String:String]
    }
    struct Prepared {var report:MainStagePatch.Report;let source:URL}
    struct Limits {var files=4096;var fileBytes:Int64=2_000_000_000;var totalBytes:Int64=4_000_000_000}
    private enum Budget:LocalizedError {case exceeded;var errorDescription:String? {"Concert hierarchy metadata exceeds 128 MB."}}
    private static func safeName(_ value:String,_ ext:String)->Bool {
        !value.isEmpty && value.count<=240 && value==URL(fileURLWithPath:value).lastPathComponent && !value.contains("\\") && !value.contains("\0") && value.lowercased().hasSuffix("."+ext)
    }
    private static func directory(_ file:URL,in root:URL)throws {
        let base=root.resolvingSymlinksInPath().standardizedFileURL.path,path=file.resolvingSymlinksInPath().standardizedFileURL.path
        let values=try file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard (path==base || path.hasPrefix(base+"/")),values.isDirectory==true,values.isSymbolicLink != true else{throw MainStagePatch.Failure.invalid("Unsafe concert node directory.")}
    }
    private static func document(_ file:URL,in root:URL)throws->[String:Any] {
        guard let object=try PropertyListSerialization.propertyList(from:MainStagePatch.read(file,in:root),options:[],format:nil) as? [String:Any] else{throw MainStagePatch.Failure.invalid("Invalid concert node metadata.")};return object
    }
    static func inspect(_ concert:URL)throws->Inventory {
        guard concert.pathExtension.lowercased()=="concert" else{throw MainStagePatch.Failure.invalid("Choose a MainStage .concert package.")}
        try directory(concert,in:concert)
        let rootBytes=try MainStagePatch.read(concert.appendingPathComponent("data.plist"),in:concert)
        guard (try PropertyListSerialization.propertyList(from:rootBytes,options:[],format:nil)) is [String:Any] else{throw MainStagePatch.Failure.invalid("Invalid concert document metadata.")}
        var entries:[Entry]=[],seen=Set<String>(),total=0
        func visit(_ path:String,_ ancestors:[String])throws {
            guard entries.count<1024,path.count<=1000,ancestors.count<32,seen.insert(path).inserted else{throw MainStagePatch.Failure.invalid("Excessive or repeated concert hierarchy.")}
            let file=concert.appendingPathComponent(path,isDirectory:true),name=URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent
            let children:[String]
            do {
                try directory(file,in:concert)
                let bytes=try MainStagePatch.read(file.appendingPathComponent("data.plist"),in:concert)
                total+=bytes.count
                guard total<=128_000_000 else{throw Budget.exceeded}
                guard let data=try PropertyListSerialization.propertyList(from:bytes,options:[],format:nil) as? [String:Any],
                      data["nodes"]==nil || data["nodes"] is [String],data["channels"]==nil || data["channels"] is [[String:Any]] else{throw MainStagePatch.Failure.invalid("Unsupported concert node structure.")}
                children=data["nodes"] as? [String] ?? []
                guard Set(children).count==children.count,children.allSatisfy({safeName($0,"patch")}),children.count<=1024 else{throw MainStagePatch.Failure.invalid("Unsafe or duplicate child patch reference.")}
                let title=((data["patch"] as? [String:Any])?["engineNode"] as? [String:Any])?["name"] as? String ?? name
                guard !title.isEmpty,title.count<=200 else{throw MainStagePatch.Failure.invalid("Unsupported concert node name.")}
                entries.append(.init(id:path,path:path,name:title,ancestors:ancestors,children:children,metadataSHA256:AssetDigest.sha256(bytes),channelCount:(data["channels"] as? [[String:Any]])?.count ?? 0,issue:nil))
            } catch {
                if path=="Concert.patch" || error is Budget {throw error}
                entries.append(.init(id:path,path:path,name:String(name.prefix(200)),ancestors:ancestors,children:[],metadataSHA256:nil,channelCount:0,issue:error.localizedDescription))
                return
            }
            // Global traversal failures propagate; a child failure must not append
            // a second copy of its already recorded parent or bypass a bound.
            for child in children {try visit(path+"/"+child,ancestors+[path])}
        }
        try visit("Concert.patch",[])
        return .init(name:String(concert.deletingPathExtension().lastPathComponent.prefix(180)),documentSHA256:AssetDigest.sha256(rootBytes),entries:entries)
    }
    private static func files(in root:URL,limit:Int)throws->[String] {
        guard let iterator=FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey]) else{throw MainStagePatch.Failure.invalid("Could not enumerate the selected concert.")}
        var result:[String]=[],count=0
        let base=root.resolvingSymlinksInPath().standardizedFileURL.path
        for case let file as URL in iterator {
            count+=1;guard count<=limit else{throw MainStagePatch.Failure.invalid("Concert file/directory limit exceeded.")}
            let path=file.standardizedFileURL.path,values=try file.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey])
            guard values.isSymbolicLink != true,path.hasPrefix(base+"/"),values.isDirectory==true || values.isRegularFile==true else{throw MainStagePatch.Failure.invalid("Concert contains an unsafe symbolic link or nonregular asset.")}
            if values.isRegularFile==true {let relative=String(path.dropFirst(base.count+1));guard relative.count<=1000 else{throw MainStagePatch.Failure.invalid("Oversized concert asset path.")};result.append(relative)}
        }
        return result.sorted()
    }
    /// Recheck the retained concert before conversion creates catalog assets.
    @MainActor static func verifyRetained(_ report:MainStagePatch.Report,in source:URL,cancelled:()->Bool={false})async throws {
        guard let selection=report.concertSelection else{return}
        let bytes=try MainStagePatch.verifiedRead(source.appendingPathComponent("concert-manifest.json"),in:source,sha256:report.preservedFiles["concert-manifest.json"])
        let manifest=try JSONDecoder().decode(Manifest.self,from:bytes)
        guard manifest.version==1,manifest.selection==selection,manifest.files.count<=4096 else{throw MainStagePatch.Failure.invalid("Invalid retained concert manifest.")}
        let original=source.appendingPathComponent("Original.concert",isDirectory:true)
        try directory(original,in:source)
        guard Set(try files(in:original,limit:4096))==Set(manifest.files.keys) else{throw MainStagePatch.Failure.invalid("Retained concert file inventory changed. Import the original concert again.")}
        var total:Int64=0
        for path in manifest.files.keys.sorted() {
            guard !path.hasPrefix("/"),!path.contains("\\"),path.count<=1000,path.split(separator:"/",omittingEmptySubsequences:false).allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}) else{throw MainStagePatch.Failure.invalid("Unsafe retained concert path.")}
            let file=original.appendingPathComponent(path)
            let size=Int64(try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max)
            guard size>=0,size<=2_000_000_000,size<=4_000_000_000-total else{throw MainStagePatch.Failure.invalid("Retained concert exceeds its copy budget.")}
            let hash=try await ManagedImportAssets.fingerprint(file,maximum:min(2_000_000_000,4_000_000_000-total),cancelled:cancelled)
            guard hash==manifest.files[path] else{throw MainStagePatch.Failure.invalid("Retained concert source changed. Import the original concert again before converting.")}
            total+=size
        }
    }
    /// A separate derived view references byte-identical original CSTs. Complete
    /// original concert bytes and unknown metadata remain beside it in the archive.
    @MainActor static func prepare(_ inventory:Inventory,source:URL,selection:String,to destination:URL,limits:Limits=Limits(),cancelled:()->Bool={false})async throws->Prepared {
        guard limits.files>0,limits.fileBytes>=0,limits.totalBytes>=0,let entry=inventory.entries.first(where:{$0.id==selection}),entry.issue==nil,entry.children.isEmpty else{throw MainStagePatch.Failure.invalid("Choose one valid performance patch explicitly. Set/concert nodes are retained as parent contexts.")}
        guard try inspect(source)==inventory else{throw MainStagePatch.Failure.invalid("The concert hierarchy changed. Inspect it again before selecting a patch.")}
        let manager=FileManager.default
        guard !manager.fileExists(atPath:destination.path) else{throw MainStagePatch.Failure.invalid("Concert archive destination already exists.")}
        try manager.createDirectory(at:destination,withIntermediateDirectories:true)
        var complete=false;defer{if !complete{try? manager.removeItem(at:destination)}}
        let view=destination.appendingPathComponent("Source.patch",isDirectory:true),original=view.appendingPathComponent("Original.concert",isDirectory:true)
        try manager.createDirectory(at:original,withIntermediateDirectories:true)
        let paths=try files(in:source,limit:limits.files)
        var hashes:[String:String]=[:],total:Int64=0
        for path in paths {
            if cancelled(){throw CancellationError()}
            let from=source.appendingPathComponent(path),to=original.appendingPathComponent(path)
            try manager.createDirectory(at:to.deletingLastPathComponent(),withIntermediateDirectories:true)
            let hash=try await ManagedImportAssets.fingerprint(from,maximum:limits.fileBytes,cancelled:cancelled)
            let count=try await ManagedImportAssets.copy(from,to:to,maximum:min(limits.fileBytes,max(0,limits.totalBytes-total)),cancelled:cancelled)
            total+=count
            guard try await ManagedImportAssets.fingerprint(to,maximum:limits.fileBytes,cancelled:cancelled)==hash else{throw MainStagePatch.Failure.invalid("Concert asset changed while being archived.")};hashes[path]=hash
        }
        let retainedInventory=try inspect(original)
        guard try files(in:source,limit:limits.files)==paths,retainedInventory.documentSHA256==inventory.documentSHA256,retainedInventory.entries==inventory.entries else{throw MainStagePatch.Failure.invalid("Concert files or metadata changed while being archived.")}
        for path in paths {
            guard try await ManagedImportAssets.fingerprint(source.appendingPathComponent(path),maximum:limits.fileBytes,cancelled:cancelled)==hashes[path] else{throw MainStagePatch.Failure.invalid("Concert changed during capture. No source view was published.")}
        }
        var derived=try document(original.appendingPathComponent(entry.path+"/data.plist"),in:original),channels:[[String:Any]]=[],origins:[String:String]=[:]
        for (scopeIndex,path) in (entry.ancestors+[entry.path]).enumerated() {
            let metadata=try document(original.appendingPathComponent(path+"/data.plist"),in:original)
            for (index,value) in (metadata["channels"] as? [[String:Any]] ?? []).enumerated() {
                guard let file=value["Filename"] as? String,safeName(file,"cst"),channels.count<128 else{throw MainStagePatch.Failure.invalid("Unsafe channel reference or more than 128 inherited/patch channels.")}
                let name="scope-\(scopeIndex)-channel-\(index).cst"
                let raw:Data?
                do {raw=try MainStagePatch.read(original.appendingPathComponent(path+"/"+file),in:original)}
                catch where MainStagePatch.isMissingFile(error) {
                    // Keep its declaration/origin without inventing a CST. The
                    // derived parser creates an explicit metadata-backed source.
                    raw=nil
                }
                if let raw {try raw.write(to:view.appendingPathComponent(name),options:.withoutOverwriting)}
                var channel=value;channel["Filename"]=name;channel["StageKeys.sourceScope"]=path
                channels.append(channel);origins[name]=path+"/"+file
            }
        }
        let identities=Dictionary(grouping:channels.indices.compactMap{index->(String,Int)? in guard let id=channels[index]["UUID"] as? String,!id.isEmpty else{return nil};return (id,index)},by:{$0.0})
        for repeated in identities.values where repeated.count>1 {for (_,index) in repeated {channels[index]["StageKeys.unresolvedReason"]="A repeated inherited channel identity requires alias/override resolution. It was not duplicated into active instruments."}}
        let manifest=Manifest(version:1,inventory:inventory,selection:selection,files:hashes,channelOrigins:origins),encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let manifestBytes=try encoder.encode(manifest)
        guard manifestBytes.count<=16_000_000 else{throw MainStagePatch.Failure.invalid("Concert manifest exceeds its metadata limit.")}
        try manifestBytes.write(to:view.appendingPathComponent("concert-manifest.json"),options:.withoutOverwriting)
        derived["channels"]=channels;derived["nodes"]=[];derived["StageKeys.concertSelection"]=selection;derived["StageKeys.concertManifestSHA256"]=AssetDigest.sha256(manifestBytes)
        try PropertyListSerialization.data(fromPropertyList:derived,format:.binary,options:0).write(to:view.appendingPathComponent("data.plist"),options:.withoutOverwriting)
        if cancelled(){throw CancellationError()}
        var report=try MainStagePatch.inspect(view);report.sourceArchiveID=destination.lastPathComponent
        try encoder.encode(report).write(to:destination.appendingPathComponent("conversion-report.json"),options:.withoutOverwriting)
        complete=true;return .init(report:report,source:view)
    }
}
