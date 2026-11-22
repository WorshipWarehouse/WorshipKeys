import Foundation
import AVFoundation
import zlib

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
    private static let samplerControlMarker="Ableton sampler scalar controls v1"
    private static let samplerPaths=["Pitch/TransposeKey/Manual","Pitch/TransposeFine/Manual","VolumeAndPan/Volume/Manual","VolumeAndPan/Envelope/AttackTime/Manual","VolumeAndPan/Envelope/DecayTime/Manual","VolumeAndPan/Envelope/SustainLevel/Manual","VolumeAndPan/Envelope/ReleaseTime/Manual","VolumeAndPan/VolumeVelScale/Manual"]
    private struct SamplerControls {
        let transpose:Int,fine:Double,volume:Double
        let envelope:[Int:Double]
        let velocityDepth:Double?
        init(_ node:Node)throws {
            transpose=try node.integer("Pitch/TransposeKey/Manual",0)
            fine=try node.number("Pitch/TransposeFine/Manual",0);volume=try node.number("VolumeAndPan/Volume/Manual",0)
            guard (-96...96).contains(transpose),(-1200...1200).contains(fine),(-96...36).contains(volume) else{throw Failure(detail:"Unsupported source tuning or volume; no values were clipped.")}
            var times:[Int:Double]=[:]
            for (path,stage) in [("AttackTime",1),("DecayTime",3),("SustainLevel",4),("ReleaseTime",5)] {
                let key="VolumeAndPan/Envelope/"+path+"/Manual"
                if node.at(key) != nil {
                    let raw=try node.number(key),value=stage==4 ? raw:raw/1000
                    guard (0...(stage==4 ? 1:120)).contains(value) else{throw Failure(detail:"Unsupported source amplitude envelope value.")};times[stage]=value
                }
            }
            envelope=times
            if node.at("VolumeAndPan/VolumeVelScale/Manual") != nil {
                let value=try node.number("VolumeAndPan/VolumeVelScale/Manual")
                guard (0...1).contains(value) else{throw Failure(detail:"Unsupported source amplitude velocity depth.")};velocityDepth=value
            } else {velocityDepth=nil}
        }
        func apply(to layer:inout [String:Any])throws {
            // This template's generic vibrato is not authored by the source.
            if var lfos=layer["LFOs"] as? [[String:Any]] {for index in lfos.indices{lfos[index]["enabled"]=false};layer["LFOs"]=lfos}
            if !envelope.isEmpty {
                guard var envelopes=layer["Envelopes"] as? [[String:Any]],!envelopes.isEmpty,var stages=envelopes[0]["Stages"] as? [[String:Any]] else{throw Failure(detail:"Native sampler template has no amplitude envelope.")}
                for (stage,value) in envelope {
                    guard stages.contains(where:{$0["stage"] as? Int==stage}) else{throw Failure(detail:"Native sampler template lacks a required envelope stage.")}
                    for index in stages.indices where stages[index]["stage"] as? Int==stage {stages[index][stage==4 ? "level":"time"]=stage==4 ? value:max(0.001,value)}
                }
                envelopes[0]["Stages"]=stages;layer["Envelopes"]=envelopes
            }
            if var connections=layer["Connections"] as? [[String:Any]] {
                connections.removeAll{$0["source"] as? Int==268435456 && $0["destination"] as? Int==816840704}
                if !envelope.isEmpty {
                    guard connections.contains(where:{$0["source"] as? Int==536870912 && $0["destination"] as? Int==1343225856}) else{throw Failure(detail:"Native sampler template lacks its expected amplitude envelope route.")}
                    for index in connections.indices where connections[index]["source"] as? Int==536870912 && connections[index]["destination"] as? Int==1343225856 {connections[index]["transform"]=2}
                }
                if let velocityDepth {
                    guard connections.contains(where:{$0["source"] as? Int==301 && $0["destination"] as? Int==1343225856}) else{throw Failure(detail:"Native sampler template lacks its expected amplitude velocity route.")}
                    for index in connections.indices where connections[index]["source"] as? Int==301 && connections[index]["destination"] as? Int==1343225856 {connections[index]["scale"] = -96*velocityDepth}
                }
                layer["Connections"]=connections
            } else if velocityDepth != nil || !envelope.isEmpty {throw Failure(detail:"Native sampler template lacks amplitude connections.")}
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
                    let controls=try SamplerControls(source.node)
                    var state=template,instrument=state["Instrument"] as! [String:Any],native=(instrument["Layers"] as! [[String:Any]])[0],zones:[[String:Any]]=[],refs:[String:String]=[:],waveIDs:[String:Int]=[:]
                    for part in source.node.all("MultiSamplePart") where try part.flag("IsActive") {
                        guard let ref=part.at("SampleRef/FileRef") else{throw Failure(detail:"Missing sample reference.")}
                        if cancelled(){throw CancellationError()}
                        let original=try sampleURL(ref,root:sampleRoot)
                        let size=Int64(try original.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max)
                        guard size>=0,size<=limits.fileBytes else{throw Failure(detail:"Sample exceeds the per-file copy limit.")}
                        let hash=try await ManagedImportAssets.fingerprint(original,maximum:limits.fileBytes,cancelled:cancelled)
                        let destination:URL
                        if let saved=shared[hash] {destination=saved}
                        else {
                            guard size<=limits.totalBytes-totalBytes else{throw Failure(detail:"Sample batch exceeds its total copy limit.")}
                            destination=library.appendingPathComponent(prefix+"-"+hash+"."+original.pathExtension.lowercased())
                            guard !manager.fileExists(atPath:destination.path) else{throw Failure(detail:"Asset destination already exists.")}
                            let copied=try await ManagedImportAssets.copy(original,to:destination,maximum:limits.fileBytes,cancelled:cancelled)
                            assets.append(destination)
                            guard copied==size,try await ManagedImportAssets.fingerprint(destination,maximum:limits.fileBytes,cancelled:cancelled)==hash else{throw Failure(detail:"Sample changed during copying.")}
                            totalBytes+=copied;shared[hash]=destination
                        }
                        let audio=try AVAudioFile(forReading:destination)
                        let lo=try part.integer("KeyRange/Min",0),hi=try part.integer("KeyRange/Max",127),vl=try part.integer("VelocityRange/Min",1),vh=try part.integer("VelocityRange/Max",127)
                        let start=try part.integer("SampleStart",0),end=try part.integer("SampleEnd",Int(audio.length)-1),root=try part.integer("RootKey",60)-controls.transpose
                        guard (0...127).contains(lo),(lo...127).contains(hi),(1...127).contains(vl),(vl...127).contains(vh),start>=0,end>=start,end<audio.length,(0...127).contains(root),zones.count<4096 else{throw Failure(detail:"Invalid sample map bounds.")}
                        let wave=waveIDs[hash] ?? 0x10000000+waveIDs.count;waveIDs[hash]=wave
                        let partVolume=try part.number("Volume",1),detune=try part.number("Detune",0),pan=try part.number("Panorama",0)
                        let gain=partVolume>0 ? controls.volume+20*log10(partVolume):0,fine=controls.fine+detune
                        guard (0...16).contains(partVolume),(-4800...4800).contains(fine),(-1...1).contains(pan),(-144...36).contains(gain),try part.number("SustainLoop/Crossfade",0)==0 else{throw Failure(detail:"Unsupported zone gain, tuning, pan or loop crossfade; source values remain archived.")}
                        var zone:[String:Any]=["ID":zones.count,"name":ref.string("Name"),"enabled":partVolume>0,"waveform":wave,"min key":lo,"max key":hi,"min vel":vl,"max vel":vh,"root key":root,"sample start":start,"sample end":end,"gain":gain,"pan":pan*100,"fine tune":fine]
                        let mode=try part.integer("SustainLoop/Mode",3)
                        guard mode==1 || mode==3 else{throw Failure(detail:"Unsupported loop direction/mode.")};zone["loop enabled"]=mode==1
                        if mode==1 {let a=try part.integer("SustainLoop/Start",start),b=try part.integer("SustainLoop/End",end);guard a>=start,b>a,b<=end else{throw Failure(detail:"Invalid loop bounds.")};zone["loop start"]=a;zone["loop end"]=b}
                        zones.append(zone);refs["Sample:\(wave)"]=destination.path
                    }
                    guard !zones.isEmpty else{throw Failure(detail:"No active sample zones.")}
                    native["ID"]=0;native["name"]=source.name;native["Zones"]=zones;native["Filters"]=["ID":0,"enabled":false,"cutoff":20000.0,"resonance":0.0]
                    try controls.apply(to:&native)
                    // AUSampler ignores the zone's serialized enabled flag on
                    // this runtime. Keep zero-volume zones in a disabled internal
                    // bank, whose existing host gate guarantees silence.
                    var banks:[[String:Any]]=[],rules:[NativeSamplerProgram.Group]=[]
                    for enabled in [true,false] {
                        let selected=zones.filter{($0["enabled"] as? Bool ?? true)==enabled}
                        guard !selected.isEmpty else{continue}
                        let id=banks.count;var bank=native;bank["ID"]=id;bank["Zones"]=selected
                        if var connections=bank["Connections"] as? [[String:Any]] {for index in connections.indices{for key in ["source","destination","control"] {if let value=connections[index][key] as? Int,value>=0x10000000 {connections[index][key]=value+id*256}}};bank["Connections"]=connections}
                        banks.append(bank);rules.append(.init(name:enabled ? source.name:"Zero-volume source zones",layer:id,low:0,high:127,velocityLow:1,velocityHigh:127,controller:nil,enabled:enabled))
                    }
                    instrument["Layers"]=banks;state["Instrument"]=instrument;state["file-references"]=refs
                    let program=NativeSamplerProgram(groups:rules,notes:[Self.samplerControlMarker,"Selective Ableton sampler-control approximation. Envelope curves, velocity attenuation law, filters, modulation and source processing remain unverified."],compactGroups:true,conversionVersion:6)
                    state["StageKeys.NativeSampler"]=try JSONEncoder().encode(program)
                    let preset=library.appendingPathComponent(prefix+"-"+source.id+".aupreset")
                    try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0).write(to:preset,options:.atomic);assets.append(preset)
                    let sound=ExternalSound(kind:.samplerPreset,name:source.name,fileName:preset.lastPathComponent,nativeSampler:program)
                    let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys];definitionID=AssetDigest.sha256(try encoder.encode(sound));definitions.append(.init(id:definitionID!,sound:sound));layer.external=sound
                    used.insert(preset);used.formUnion(refs.values.map{URL(fileURLWithPath:$0)})
                    findings.append("Sample zones/velocity groups stay in this instrument. Source coarse/fine tuning, zone levels/pan and explicit amplitude stage values are translated. Envelope curves and velocity attenuation law remain approximate; filters, source modulation and processors remain untranslated.")
                    if rules.contains(where:{!$0.enabled}) {findings.append("Zero-volume zones are retained in an inactive internal sampler bank so they remain silent; they do not become separate strips.")}
                } catch is CancellationError {throw CancellationError()}
                catch {findings.append(error.localizedDescription);if error.localizedDescription.contains("Missing sample:"){failedClass = .missingAssets}}
            } else {findings.append("Unsupported/ambiguous instrument or selector behavior; original hierarchy retained, source remains silent.")}
            let componentID=AssetDigest.sha256(Data((source.id+"/instrument").utf8))
            let component=PerformanceDeconstruction.Component(id:componentID,name:source.node.name,kind:.instrument,scope:.strip,classification:layer.external==nil ? failedClass:.approximated,detail:findings.joined(separator:" "),parameters:["sourcePath":source.node.path,"sampleZones":String(source.node.all("MultiSamplePart").count),"hierarchy":source.node.ancestry.filter{$0.name=="InstrumentBranchPreset" || $0.name=="GroupDevicePreset"}.map{"\($0.name)[\($0.ordinal)]"}.joined(separator:" > ")],destination:layer.external==nil ? .sourceArchive:.instrumentDefinition)
            let mapped=layer.external?.nativeSampler?.notes.contains(Self.samplerControlMarker)==true
            var values:[String:String]=[:]
            for path in Self.samplerPaths {if let value=source.node.at(path)?.attributes["Value"] {values[path]=String(value.prefix(2000))}}
            let controls=PerformanceDeconstruction.Component(id:AssetDigest.sha256(Data((source.id+"/sampler-controls").utf8)),name:"Source sampler controls",kind:.sourceParameters,scope:.instrumentDefinition,classification:mapped ? .approximated:.unsupported,detail:mapped ? "Explicit tuning, zone gain/pan and amplitude stage/velocity-depth scalars are correlated with native controls. Millisecond time values become seconds. Envelope curves and velocity/pan response are not verified equivalent. Bounded source scalar previews are shown; complete original values remain archived.":"Source controls remain archived. Existing library definitions keep their saved edits and are not silently retransformed; this definition has no verified new scalar-translation record.",parameters:values,destination:mapped ? .instrumentDefinition:.sourceArchive)
            let modulation=PerformanceDeconstruction.Component(id:AssetDigest.sha256(Data((source.id+"/sampler-modulation").utf8)),name:"Source filters and modulation",kind:.processor,scope:.instrumentDefinition,classification:.unsupported,detail:"Source filter, LFO, modulation routes and envelope shapes remain archived. Unrelated template vibrato is disabled in newly translated definitions.",destination:.sourceArchive)
            var snapshot=layer;snapshot.external=nil;snapshot.pluginState=nil;snapshot.mainStageSource=nil
            sources.append(.init(id:source.id,name:source.name,role:.instrument,file:"source.adg",sha256:report.hash,sampleReferences:references,status:layer.external==nil ? (failedClass == .missingAssets ? .missingAssets:.unsupported):.translated,findings:findings,definitionID:definitionID,stripState:snapshot,components:[component,controls,modulation]));layers[source.id]=layer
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
}
