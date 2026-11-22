import Foundation
import AVFoundation
import zlib
import CryptoKit
import Darwin

/// Selective ADG/ADV adapter. Node/schema handling reuses StageKeys-authored
/// AbletonImport from 6b40d35; it does not restore the old flattened importer.
enum AbletonImport {
    struct Failure:LocalizedError {let detail:String;var errorDescription:String?{"Ableton import: "+detail}}
    final class Node {
        let name:String,attributes:[String:String],ordinal:Int
        weak var parent:Node?
        var children:[Node]=[]
        init(_ name:String,_ attributes:[String:String],_ ordinal:Int){self.name=name;self.attributes=attributes;self.ordinal=ordinal}
        func at(_ path:String)->Node? {path.split(separator:"/").reduce(Optional(self)){node,key in node?.children.first{$0.name==key}}}
        func string(_ path:String,_ fallback:String="")->String {at(path)?.attributes["Value"] ?? fallback}
        func number(_ path:String,_ fallback:Double=0)throws->Double {
            guard let raw=at(path)?.attributes["Value"] else{return fallback}
            guard let value=Double(raw),value.isFinite,abs(value)<=1e12 else{throw Failure(detail:"Invalid number at "+path)};return value
        }
        func integer(_ path:String,_ fallback:Int)throws->Int {let n=try number(path,Double(fallback));guard n.rounded()==n else{throw Failure(detail:"Nonintegral value at "+path)};return Int(n)}
        func flag(_ path:String,_ fallback:Bool=true)throws->Bool {
            guard let value=at(path)?.attributes["Value"] else{return fallback}
            guard ["true","false","0","1"].contains(value) else{throw Failure(detail:"Invalid flag at "+path)};return value=="true" || value=="1"
        }
        func all(_ name:String)->[Node] {(self.name==name ? [self]:[])+children.flatMap{$0.all(name)}}
        var ancestry:[Node] {var result:[Node]=[],node=parent;while let current=node{result.append(current);node=current.parent};return result}
        var path:String {(ancestry.reversed()+[self]).map{$0.name+"[\($0.ordinal)]"}.joined(separator:"/")}
    }
    private final class Parser:NSObject,XMLParserDelegate {
        var root:Node?,stack:[Node]=[],count=0,rejected=false
        func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]) {
            count+=1
            guard count<=100_000,stack.count<64,name.count<=100,attributes.count<=64,attributes.allSatisfy({$0.key.count<=100 && $0.value.count<=4000}) else{rejected=true;parser.abortParsing();return}
            let node=Node(name,attributes,count);node.parent=stack.last
            if let parent=stack.last {parent.children.append(node)} else{root=node};stack.append(node)
        }
        func parser(_ parser:XMLParser,didEndElement:String,namespaceURI:String?,qualifiedName:String?){if !stack.isEmpty{stack.removeLast()}}
    }
    struct Source {
        let id,name:String,node:Node
        let low,high:Int
        let gain:Float,pan:Float,enabled:Bool
        let supported:Bool
        let findings:[String]
    }
    struct Report {let bytes:Data,hash,name:String,sources:[Source],root:Node}
    struct Limits {var fileBytes:Int64=2_000_000_000;var totalBytes:Int64=4_000_000_000}
    struct Prepared {let plan:PerformanceDeconstruction.Plan,assets:[URL]}
    static func inspect(_ bytes:Data,name:String)throws->Report {
        guard bytes.count<=16_000_000,name.count<=180,!name.isEmpty else{throw Failure(detail:"Oversized source or name.")}
        let xml=try expanded(bytes)
        guard let text=String(data:xml,encoding:.utf8),!text.contains("\0"),!text.uppercased().contains("<!DOCTYPE"),!text.uppercased().contains("<!ENTITY") else{throw Failure(detail:"Only bounded UTF-8 XML without entities is accepted.")}
        let delegate=Parser(),parser=XMLParser(data:xml);parser.shouldResolveExternalEntities=false;parser.delegate=delegate
        guard parser.parse(),!delegate.rejected,let root=delegate.root,root.name=="Ableton" else{throw Failure(detail:"Malformed or unsupported preset XML.")}
        // Live sets use a different track/device schema; never mistake one for a preset.
        guard root.all("LiveSet").isEmpty else{throw Failure(detail:"Live set track routing is not supported by this ADG/ADV adapter.")}
        let hash=AssetDigest.sha256(bytes)
        let devices=(root.all("OriginalSimpler")+root.all("MultiSampler")).sorted{$0.ordinal<$1.ordinal}
        let branches=root.all("InstrumentBranchPreset").filter{$0.all("InstrumentBranchPreset").count==1 && $0.all("OriginalSimpler").isEmpty && $0.all("MultiSampler").isEmpty}
        var sources:[Source]=[]
        for node in (devices+branches).sorted(by:{$0.ordinal<$1.ordinal}) {
            let owners=node.ancestry.filter{$0.name=="InstrumentBranchPreset"}+(node.name=="InstrumentBranchPreset" ? [node]:[])
            var low=0,high=127,gain=1.0,pan=0.0,enabled=true,findings=[String]()
            for owner in owners {
                low=max(low,try owner.integer("ZoneSettings/KeyRange/Min",0));high=min(high,try owner.integer("ZoneSettings/KeyRange/Max",127))
                if (try owner.integer("ZoneSettings/VelocityRange/Min",1)) != 1 {findings.append("Branch velocity gate retained but not yet executable independently of the definition.")}
                if (try owner.integer("ZoneSettings/VelocityRange/Max",127)) != 127 {findings.append("Branch velocity gate retained but not yet executable independently of the definition.")}
                if let mixer=owner.at("MixerPreset/AbletonDevicePreset/Device/AudioBranchMixerDevice") {
                    gain *= try mixer.number("Volume/Manual",1);pan += try mixer.number("Pan/Manual",0)
                    if try !mixer.flag("Speaker/Manual"){enabled=false}
                }
                if let group=owner.parent?.parent,let rack=group.at("Device/InstrumentGroupDevice") {
                    let selector=try rack.number("ChainSelector/Manual",0),minimum=try owner.number("BranchSelectorRange/Min",0),maximum=try owner.number("BranchSelectorRange/Max",127)
                    let rackEnabled=try rack.flag("On/Manual")
                    if selector<minimum || selector>maximum || !rackEnabled{enabled=false}
                    let fadeMinimum=try owner.number("BranchSelectorRange/CrossfadeMin",minimum),fadeMaximum=try owner.number("BranchSelectorRange/CrossfadeMax",maximum)
                    if fadeMinimum != minimum || fadeMaximum != maximum {findings.append("Selector crossfades are retained; dynamic/static fade laws are not reproduced.")}
                }
            }
            if node.all("MultiSamplePart").contains(where:{$0.at("SelectorRange") != nil}) {findings.append("Sample selector ranges are retained but unsupported; no selector state was guessed.")}
            guard (0...127).contains(low),(low...127).contains(high),gain.isFinite,(0...1).contains(gain),pan.isFinite,(-1...1).contains(pan) else{throw Failure(detail:"Unrepresentable branch range, gain or pan; no values were clipped.")}
            if node.name != "InstrumentBranchPreset",try !node.flag("On/Manual"){enabled=false}
            let id=AssetDigest.sha256(Data((hash+"/\(node.ordinal)").utf8)),label=owners.first?.string("Name",node.string("UserName",node.name)) ?? node.string("UserName",node.name)
            guard label.count<=200 else{throw Failure(detail:"Oversized source name.")}
            sources.append(.init(id:id,name:label,node:node,low:low,high:high,gain:Float(gain),pan:Float(pan),enabled:enabled,supported:node.name != "InstrumentBranchPreset" && findings.isEmpty,findings:findings))
        }
        guard (1...128).contains(sources.count) else{throw Failure(detail:"No recoverable preset instruments or too many sources.")}
        return Report(bytes:bytes,hash:hash,name:name,sources:sources,root:root)
    }
    private static func expanded(_ bytes:Data)throws->Data {
        guard bytes.starts(with:[0x1f,0x8b]) else{return bytes}
        var stream=z_stream();guard inflateInit2_(&stream,31,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size))==Z_OK else{throw Failure(detail:"Cannot initialize gzip decoder.")}
        defer{inflateEnd(&stream)}
        return try bytes.withUnsafeBytes {input in
            stream.next_in=UnsafeMutablePointer(mutating:input.bindMemory(to:Bytef.self).baseAddress);stream.avail_in=uInt(bytes.count)
            var result=Data(),buffer=[UInt8](repeating:0,count:65536)
            while true {
                var status:Int32=Z_OK
                let count=buffer.withUnsafeMutableBytes {out -> Int in stream.next_out=out.bindMemory(to:Bytef.self).baseAddress;stream.avail_out=65536;status=inflate(&stream,Z_NO_FLUSH);return 65536-Int(stream.avail_out)}
                guard result.count+count<=32_000_000 else{throw Failure(detail:"Expanded preset exceeds 32 MB.")};result.append(contentsOf:buffer.prefix(count))
                if status==Z_STREAM_END {guard stream.avail_in==0 else{throw Failure(detail:"Trailing gzip members/data are not supported.")};return result}
                guard status==Z_OK,count>0 else{throw Failure(detail:"Corrupt or truncated gzip preset.")}
            }
        }
    }
    /// Writes only uniquely owned assets; callers must commit their catalog before
    /// releasing ownership. Shared source audio is copied once within this batch.
    @MainActor static func prepare(_ report:Report,sampleRoot:URL,library:URL,archiveID:String,existing:[LibrarySound]=[],limits:Limits=Limits(),cancelled:()->Bool={false})async throws->Prepared {
        guard limits.fileBytes>=0,limits.totalBytes>=0 else{throw Failure(detail:"Invalid copy budget.")}
        let manager=FileManager.default,prefix="ableton-"+UUID().uuidString
        var totalBytes:Int64=0
        try manager.createDirectory(at:library,withIntermediateDirectories:true)
        var assets:[URL]=[],shared:[String:URL]=[:],sources:[PerformanceDeconstruction.Source]=[],definitions:[PerformanceDeconstruction.Definition]=[],layers:[String:Layer]=[:]
        var used=Set<URL>()
        var complete=false;defer{if !complete{for file in assets{try? manager.removeItem(at:file)}}}
        let template=try NordNative.template()
        for source in report.sources {
            await Task.yield();if cancelled(){throw CancellationError()}
            var failedClass:PerformanceDeconstruction.Classification = .unsupported
            var findings=source.findings,layer=Layer(name:source.name,instrument:-1,gain:source.gain),definitionID:String?
            layer.low=source.low;layer.high=source.high;layer.pan=source.pan;layer.muted = !source.enabled
            let token=source.id.prefix(32),uuid=String(token.prefix(8))+"-"+String(token.dropFirst(8).prefix(4))+"-"+String(token.dropFirst(12).prefix(4))+"-"+String(token.dropFirst(16).prefix(4))+"-"+String(token.dropFirst(20));layer.id=UUID(uuidString:uuid)!
            let references=Array(Set(source.node.all("FileRef").map{$0.string("Name")})).sorted()
            if let entry=existing.first(where:{$0.id=="ableton-source-"+source.id}),let sound=entry.sound {
                let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
                definitionID=AssetDigest.sha256(try encoder.encode(sound));definitions.append(.init(id:definitionID!,sound:sound))
                if var saved=entry.layer {saved.id=layer.id;layer=saved};layer.external=sound
                findings.append("Existing imported library instrument reused; its saved edits are retained.")
            } else if source.supported {
                do {
                    guard !(try source.node.flag("Player/Reverse/Manual",false)),(try source.node.number("SimplerSlicing/PlaybackMode",0))==0 else{throw Failure(detail:"Reverse/slicing playback is unsupported.")}
                    var state=template,instrument=state["Instrument"] as! [String:Any],native=(instrument["Layers"] as! [[String:Any]])[0],zones:[[String:Any]]=[],refs:[String:String]=[:],waveIDs:[String:Int]=[:]
                    for part in source.node.all("MultiSamplePart") where try part.flag("IsActive") {
                        guard let ref=part.at("SampleRef/FileRef") else{throw Failure(detail:"Missing sample reference.")}
                        if cancelled(){throw CancellationError()}
                        let original=try sampleURL(ref,root:sampleRoot)
                        let size=Int64(try original.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max)
                        guard size>=0,size<=limits.fileBytes else{throw Failure(detail:"Sample exceeds the per-file copy limit.")}
                        let hash=try await fingerprint(original,maximum:limits.fileBytes,cancelled:cancelled)
                        let destination:URL
                        if let saved=shared[hash] {destination=saved}
                        else {
                            guard size<=limits.totalBytes-totalBytes else{throw Failure(detail:"Sample batch exceeds its total copy limit.")}
                            destination=library.appendingPathComponent(prefix+"-"+hash+"."+original.pathExtension.lowercased())
                            guard !manager.fileExists(atPath:destination.path) else{throw Failure(detail:"Asset destination already exists.")}
                            let copied=try await copy(original,to:destination,maximum:limits.fileBytes,cancelled:cancelled)
                            assets.append(destination)
                            guard copied==size,try await fingerprint(destination,maximum:limits.fileBytes,cancelled:cancelled)==hash else{throw Failure(detail:"Sample changed during copying.")}
                            totalBytes+=copied;shared[hash]=destination
                        }
                        let audio=try AVAudioFile(forReading:destination)
                        let lo=try part.integer("KeyRange/Min",0),hi=try part.integer("KeyRange/Max",127),vl=try part.integer("VelocityRange/Min",1),vh=try part.integer("VelocityRange/Max",127)
                        let start=try part.integer("SampleStart",0),end=try part.integer("SampleEnd",Int(audio.length)-1),root=try part.integer("RootKey",60)
                        guard (0...127).contains(lo),(lo...127).contains(hi),(1...127).contains(vl),(vl...127).contains(vh),start>=0,end>=start,end<audio.length,(0...127).contains(root),zones.count<4096 else{throw Failure(detail:"Invalid sample map bounds.")}
                        let wave=waveIDs[hash] ?? 0x10000000+waveIDs.count;waveIDs[hash]=wave
                        var zone:[String:Any]=["ID":zones.count,"name":ref.string("Name"),"enabled":true,"waveform":wave,"min key":lo,"max key":hi,"min vel":vl,"max vel":vh,"root key":root,"sample start":start,"sample end":end,"gain":0,"pan":0]
                        let mode=try part.integer("SustainLoop/Mode",3)
                        guard mode==1 || mode==3 else{throw Failure(detail:"Unsupported loop direction/mode.")};zone["loop enabled"]=mode==1
                        if mode==1 {let a=try part.integer("SustainLoop/Start",start),b=try part.integer("SustainLoop/End",end);guard a>=start,b>a,b<=end else{throw Failure(detail:"Invalid loop bounds.")};zone["loop start"]=a;zone["loop end"]=b}
                        zones.append(zone);refs["Sample:\(wave)"]=destination.path
                    }
                    guard !zones.isEmpty else{throw Failure(detail:"No active sample zones.")}
                    native["ID"]=0;native["name"]=source.name;native["Zones"]=zones;native["Filters"]=["ID":0,"enabled":false,"cutoff":20000.0,"resonance":0.0]
                    instrument["Layers"]=[native];state["Instrument"]=instrument;state["file-references"]=refs
                    let program=NativeSamplerProgram(groups:[.init(name:source.name,layer:0,low:0,high:127,velocityLow:1,velocityHigh:127,controller:nil)],notes:["Selective Ableton sample-map approximation; source DSP, envelopes and MIDI remain unverified."],compactGroups:true,conversionVersion:6)
                    state["StageKeys.NativeSampler"]=try JSONEncoder().encode(program)
                    let preset=library.appendingPathComponent(prefix+"-"+source.id+".aupreset")
                    try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0).write(to:preset,options:.atomic);assets.append(preset)
                    let sound=ExternalSound(kind:.samplerPreset,name:source.name,fileName:preset.lastPathComponent,nativeSampler:program)
                    let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys];definitionID=AssetDigest.sha256(try encoder.encode(sound));definitions.append(.init(id:definitionID!,sound:sound));layer.external=sound
                    used.insert(preset);used.formUnion(refs.values.map{URL(fileURLWithPath:$0)})
                    findings.append("Sample zones/velocity groups stay in this instrument. Sampler envelopes, tuning, filters, modulation and source effects require further translation; native default response is approximate.")
                } catch is CancellationError {throw CancellationError()}
                catch {findings.append(error.localizedDescription);if error.localizedDescription.contains("Missing sample:"){failedClass = .missingAssets}}
            } else {findings.append("Unsupported/ambiguous instrument or selector behavior; original hierarchy retained, source remains silent.")}
            let componentID=AssetDigest.sha256(Data((source.id+"/instrument").utf8))
            let component=PerformanceDeconstruction.Component(id:componentID,name:source.node.name,kind:.instrument,scope:.strip,classification:layer.external==nil ? failedClass:.approximated,detail:findings.joined(separator:" "),parameters:["sourcePath":source.node.path,"sampleZones":String(source.node.all("MultiSamplePart").count),"hierarchy":source.node.ancestry.filter{$0.name=="InstrumentBranchPreset" || $0.name=="GroupDevicePreset"}.map{"\($0.name)[\($0.ordinal)]"}.joined(separator:" > ")],destination:layer.external==nil ? .sourceArchive:.instrumentDefinition)
            var snapshot=layer;snapshot.external=nil;snapshot.pluginState=nil;snapshot.mainStageSource=nil
            sources.append(.init(id:source.id,name:source.name,role:.instrument,file:"source.adg",sha256:report.hash,sampleReferences:references,status:layer.external==nil ? (failedClass == .missingAssets ? .missingAssets:.unsupported):.translated,findings:findings,definitionID:definitionID,stripState:snapshot,components:[component]));layers[source.id]=layer
        }
        for rack in report.root.all("GroupDevicePreset") {
            let descendants=report.sources.filter{$0.node.ancestry.contains(where:{$0 === rack})}
            guard !descendants.isEmpty else{continue}
            let id=AssetDigest.sha256(Data((report.hash+"/rack/\(rack.ordinal)").utf8))
            var parameters=["sourcePath":rack.path]
            for (index,child) in descendants.enumerated(){parameters["childSource\(index)"]=child.id}
            let component=PerformanceDeconstruction.Component(id:AssetDigest.sha256(Data((id+"/routing").utf8)),name:"Rack hierarchy and shared processing",kind:.routing,scope:.sharedBus,classification:.unsupported,detail:"Rack ancestors, shared processors, macros, selector automation and sends remain archive-only; no common processor is duplicated onto child strips.",parameters:parameters,destination:.sourceArchive)
            sources.append(.init(id:id,name:rack.string("Name","Instrument rack"),role:.sharedBus,file:"source.adg",sha256:report.hash,sampleReferences:[],status:.unsupported,findings:[component.detail],components:[component]))
        }
        if cancelled(){throw CancellationError()}
        let document=PerformanceDeconstruction(name:report.name,format:"Ableton ADG/ADV selective",sourceArchiveID:archiveID,sourceFiles:["source.adg":report.hash],sources:sources,definitions:definitions,findings:["Original rack hierarchy, source processors, macros, selectors, MIDI and routing remain in the retained source. Shared effects are not duplicated. Live sets/ALP packs are unsupported here."])
        guard document.valid else{throw Failure(detail:"Source report exceeds metadata bounds.")}
        for asset in assets where !used.contains(asset) {try manager.removeItem(at:asset)}
        assets=assets.filter{used.contains($0)}
        complete=true;return .init(plan:.init(document:document,preparedLayers:layers),assets:assets)
    }
    static func retain(_ report:Report,to directory:URL)throws {
        let manager=FileManager.default
        guard !manager.fileExists(atPath:directory.path) else{throw Failure(detail:"Source archive exists; no files overwritten.")}
        try manager.createDirectory(at:directory,withIntermediateDirectories:true)
        do {
            let file=directory.appendingPathComponent("source.adg");try report.bytes.write(to:file,options:.atomic)
            guard try AssetDigest.sha256(file)==report.hash else{throw Failure(detail:"Source archive verification failed.")}
        } catch {try? manager.removeItem(at:directory);throw error}
    }
    private static func sampleURL(_ ref:Node,root:URL)throws->URL {
        let name=ref.string("Name"),base=root.resolvingSymlinksInPath().standardizedFileURL
        guard !name.isEmpty,name.count<=256,name==URL(fileURLWithPath:name).lastPathComponent,!name.contains("\\"),!name.contains("\0"),name != ".",name != ".." else{throw Failure(detail:"Unsafe sample name.")}
        let relative=ref.string("RelativePath")
        let candidates:[URL]
        if !relative.isEmpty {
            guard !relative.hasPrefix("/"),!relative.contains("\\"),!relative.contains(":"),!relative.contains("\0"),relative.split(separator:"/",omittingEmptySubsequences:false).allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}) else{throw Failure(detail:"Unsafe collected sample path.")}
            let path=base.appendingPathComponent(relative)
            candidates=[path.lastPathComponent==name ? path:path.appendingPathComponent(name)]
        } else {candidates=["","Samples","Samples/Imported","Imported"].map{base.appendingPathComponent($0).appendingPathComponent(name)}}
        var matches=Set<URL>()
        for candidate in candidates {
            let resolved=candidate.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(base.path+"/"),["wav","aif","aiff","caf","flac"].contains(resolved.pathExtension.lowercased()) else{continue}
            if (try? resolved.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true {matches.insert(resolved)}
        }
        guard matches.count<=1 else{throw Failure(detail:"Ambiguous sample: "+name+". Choose a narrower sample folder or a collected relative path.")}
        if let found=matches.first{return found}
        throw Failure(detail:"Missing sample: "+name)
    }
    private static func readingHandle(_ url:URL)throws->FileHandle {
        let descriptor=open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard descriptor>=0 else{throw Failure(detail:"Could not open a regular source sample.")}
        var info=stat()
        guard fstat(descriptor,&info)==0,(info.st_mode & S_IFMT)==S_IFREG else{close(descriptor);throw Failure(detail:"Sample is not a regular file.")}
        return FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
    }
    @MainActor private static func fingerprint(_ url:URL,maximum:Int64,cancelled:()->Bool)async throws->String {
        let handle=try readingHandle(url);defer{try? handle.close()}
        var digest=SHA256(),total:Int64=0
        while true {
            if cancelled(){throw CancellationError()}
            let data=try handle.read(upToCount:1<<20) ?? Data();if data.isEmpty{break}
            guard Int64(data.count)<=maximum-total else{throw Failure(detail:"Sample grew beyond its hash/copy limit.")};total+=Int64(data.count);digest.update(data:data)
            await Task.yield()
        }
        return digest.finalize().map{String(format:"%02x",$0)}.joined()
    }
    @MainActor private static func copy(_ source:URL,to destination:URL,maximum:Int64,cancelled:()->Bool)async throws->Int64 {
        let descriptor=open(destination.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard descriptor>=0 else{throw Failure(detail:"Could not exclusively create sample copy.")}
        let output=FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        var complete=false
        defer{try? output.close();if !complete{try? FileManager.default.removeItem(at:destination)}}
        let input=try readingHandle(source);defer{try? input.close()}
        var total:Int64=0
        while true {
            if cancelled(){throw CancellationError()}
            let bytes=try input.read(upToCount:1<<20) ?? Data();if bytes.isEmpty{break}
            guard Int64(bytes.count)<=maximum-total else{throw Failure(detail:"Sample grew beyond the copy limit.")}
            try output.write(contentsOf:bytes);total+=Int64(bytes.count);await Task.yield()
        }
        try output.synchronize();complete=true;return total
    }
}
