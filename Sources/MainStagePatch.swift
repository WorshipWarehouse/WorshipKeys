import Foundation
import CryptoKit

/// Names come from instrument/preset files and authored sound metadata. Split,
/// track and section labels remain provenance, never a substitute for a known sound.
enum ImportedSoundNames {
    static func text(_ value:String?)->String? {
        guard let value else{return nil};let name=value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,name.count<=200,!name.contains("\0"),!name.contains("\n"),!name.contains("\r") else{return nil};return name
    }
    static func file(_ value:String?)->String? {
        guard let value else{return nil}
        let last=String(value.replacingOccurrences(of:"\\",with:"/").split(separator:"/").last ?? "")
        let extensions:Set<String>=["exs","cst","adg","adv","als","npno","nsmp","nsmp3","ns4p","uwknord","aupreset","sf2","sfz","wav","aif","aiff","caf","flac"]
        var name=last
        for _ in 0..<2 {let url=URL(fileURLWithPath:name);if extensions.contains(url.pathExtension.lowercased()){name=url.deletingPathExtension().lastPathComponent}}
        return text(name)
    }
    static func roleLabel(_ value:String)->Bool {
        let name=value.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        return name.range(of:"^(lower|upper|higher)( (layer|keys|keyboard|sound|split))?$",options:.regularExpression) != nil ||
            name.range(of:"^(piano|synth|organ) [abc12]$",options:.regularExpression) != nil ||
            ["originalsimpler","multisampler","sampler","instrumentbranchpreset","miditrack","unknown","missing","unresolved","empty","default","chain","rack","instrument","instrumentrack","instrumentgroupdevice"].contains(name)
    }
    static func uniqueFile(_ values:[String])->String? {
        let names=Set(values.compactMap{file($0)});return names.count==1 ? names.first:nil
    }
    static func authored(_ values:[String?])->String? {values.compactMap{text($0)}.first{!roleLabel($0)}}
    /// Refresh only unchanged automatic role labels. Explicit user names, IDs,
    /// definitions, sample bytes, playback parameters and snapshots stay intact.
    static func refresh(_ patch:inout Patch,knownNames:[String:String]=[:]) {
        guard var document=patch.deconstruction else{return}
        for index in document.sources.indices where document.sources[index].role == .instrument {
            let source=document.sources[index]
            guard let id=source.destinationLayerID,let layer=patch.layers.firstIndex(where:{$0.id==id}),
                  patch.layers[layer].name==source.name,roleLabel(source.name),
                  !(source.components?.contains{$0.parameters["displayNameIsSourceSound"]=="true"} ?? false) else{continue}
            let references=source.sampleReferences.compactMap {reference->String? in
                if reference.hasPrefix("Nord "),let separator=reference.range(of:" · ") {return authored([String(reference[separator.upperBound...])])}
                return file(reference)
            }
            let referenceNames=Set(references)
            let instrument=text(patch.layers[layer].external?.name).flatMap{$0 != source.name || !roleLabel($0) ? $0:nil}
            guard let name=text(knownNames[source.id]) ?? instrument ?? (referenceNames.count==1 ? referenceNames.first:nil),name != source.name else{continue}
            patch.layers[layer].name=name;document.sources[index].name=name
            if let component=document.sources[index].components?.firstIndex(where:{$0.kind == .instrument}),document.sources[index].components![component].parameters.count<128 {
                document.sources[index].components![component].parameters["displayNameIsSourceSound"]="true"
            }
            if document.sources[index].stripState != nil {document.sources[index].stripState!.name=name}
            let note="Original source label: "+source.name
            if document.sources[index].findings.count<1024 && !document.sources[index].findings.contains(note){document.sources[index].findings.append(note)}
        }
        patch.deconstruction=document
    }
}

extension ImportedSoundNames {
    static func unusedMainStage(_ entry:LibrarySound,base:URL,remaining:inout Int)throws->String? {
        let prefix="mainstage-channel-"
        guard entry.id.hasPrefix(prefix),let archive=entry.sourceArchiveID,UUID(uuidString:archive) != nil else{return nil}
        let expected=String(entry.id.dropFirst(prefix.count).prefix(64))
        guard expected.count==64,expected.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}) else{return nil}
        let root=base.appendingPathComponent("MainStage Sources/"+archive+"/Source.patch")
        let info=try root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory==true,info.isSymbolicLink != true,root.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base.resolvingSymlinksInPath().standardizedFileURL.path+"/") else{return nil}
        func read(_ name:String)throws->Data {
            let url=root.appendingPathComponent(name),size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size>=0,size<=remaining,size<=16_000_000 else{throw MainStagePatch.Failure.invalid("Source-name metadata exceeds its lookup budget.")}
            let bytes=try MainStagePatch.read(url,in:root)
            guard bytes.count<=remaining else{throw MainStagePatch.Failure.invalid("Source-name metadata changed during lookup.")};remaining-=bytes.count;return bytes
        }
        let bytes=try read("data.plist"),metadataHash=AssetDigest.sha256(bytes)
        guard let metadata=try PropertyListSerialization.propertyList(from:bytes,options:[],format:nil) as? [String:Any],let channels=metadata["channels"] as? [[String:Any]],channels.count<=128 else{return nil}
        var origins:[String:String]=[:]
        if let hash=metadata["StageKeys.concertManifestSHA256"] as? String {
            let bytes=try read("concert-manifest.json");guard AssetDigest.sha256(bytes)==hash else{return nil}
            let manifest=try JSONDecoder().decode(MainStageConcert.Manifest.self,from:bytes)
            guard manifest.version==1,manifest.channelOrigins.count<=128 else{return nil};origins=manifest.channelOrigins
        }
        var names=Set<String>()
        for row in channels where row["Channel_inputIsBus"] as? Bool != true {
            guard let file=row["Filename"] as? String,file==URL(fileURLWithPath:file).lastPathComponent,file.lowercased().hasSuffix(".cst") else{continue}
            let context=AssetDigest.sha256(Data((metadataHash+"/"+file).utf8))
            if entry.id.contains("-v2-") && !entry.id.hasPrefix(prefix+expected+"-v2-"+context+"-"){continue}
            let bytes=try read(file);guard AssetDigest.sha256(bytes)==expected else{continue}
            let channel=MainStagePatch.Channel(name:row["Channel_name"] as? String ?? file,file:file,sha256:expected,instruments:MainStagePatch.instrumentReferences(bytes),devices:try MainStagePatch.devices(bytes),hasMappings:false,hasMIDIState:false,originalFileName:origins[file])
            if let name=text(channel.soundName){names.insert(name)}
        }
        return names.count==1 ? names.first:nil
    }
    static func unusedAbleton(_ entry:LibrarySound,base:URL,remaining:inout Int)throws->String? {
        guard entry.id.hasPrefix("ableton-source-"),let archive=entry.sourceArchiveID,UUID(uuidString:archive) != nil else{return nil}
        let root=base.appendingPathComponent("Ableton Sources").appendingPathComponent(archive)
        let info=try root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory==true,info.isSymbolicLink != true,root.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base.resolvingSymlinksInPath().standardizedFileURL.path+"/") else{return nil}
        func read(_ name:String)throws->Data {
            let url=root.appendingPathComponent(name),size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size>=0,size<=remaining,size<=16_000_000 else{throw MainStagePatch.Failure.invalid("Source-name metadata exceeds its lookup budget.")}
            let bytes=try MainStagePatch.read(url,in:root)
            guard bytes.count<=remaining else{throw MainStagePatch.Failure.invalid("Source-name metadata changed during lookup.")};remaining-=bytes.count;return bytes
        }
        for name in ["source.adg","source.als"] {
            guard FileManager.default.fileExists(atPath:root.appendingPathComponent(name).path) else{continue}
            let bytes=try read(name)
            if let report=try? AbletonImport.inspect(bytes,name:entry.name),let source=report.sources.first(where:{"ableton-source-"+$0.id==entry.id}) {return source.name}
            if FileManager.default.fileExists(atPath:root.appendingPathComponent("pack-manifest.json").path) {
                let manifest=try JSONDecoder().decode(AbletonPack.SelectionManifest.self,from:read("pack-manifest.json"))
                guard manifest.version==1,manifest.memberSHA256==AssetDigest.sha256(bytes),manifest.packSHA256.count==64,manifest.memberID.count==64 else{return nil}
                let title=String((file(manifest.memberName) ?? entry.name).prefix(180))
                let report=try AbletonImport.inspect(bytes,name:title,context:manifest.packSHA256+"/"+manifest.memberID)
                if let source=report.sources.first(where:{"ableton-source-"+$0.id==entry.id}) {return source.name}
            }
        }
        return nil
    }
    /// Bounded, hash-checked metadata lookup for older imports whose saved labels
    /// predate sound naming. It never loads a plug-in or modifies source bytes.
    static func archived(_ document:PerformanceDeconstruction,base:URL,remaining:inout Int)throws->[String:String] {
        guard UUID(uuidString:document.sourceArchiveID) != nil else{return [:]}
        let folder:String
        if document.format.hasPrefix("Ableton") {folder="Ableton Sources"}
        else if document.format.hasPrefix("Nord") {folder="Nord Program Sources"}
        else if document.format.hasPrefix("MainStage") {folder="MainStage Sources"}
        else {return [:]}
        var root=base.appendingPathComponent(folder).appendingPathComponent(document.sourceArchiveID)
        if folder=="MainStage Sources" {root.appendPathComponent("Source.patch")}
        let values=try root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard values.isDirectory==true,values.isSymbolicLink != true,root.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base.resolvingSymlinksInPath().standardizedFileURL.path+"/") else{return [:]}
        func read(_ name:String)throws->Data {
            guard let hash=document.sourceFiles[name],remaining>0 else{throw MainStagePatch.Failure.invalid("Source-name metadata is unavailable.")}
            let file=root.appendingPathComponent(name),size=try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size>=0,size<=remaining,size<=16_000_000 else{throw MainStagePatch.Failure.invalid("Source-name metadata exceeds its lookup budget.")}
            let bytes=try MainStagePatch.verifiedRead(file,in:root,sha256:hash)
            guard bytes.count<=remaining else{throw MainStagePatch.Failure.invalid("Source-name metadata changed during lookup.")}
            remaining-=bytes.count;return bytes
        }
        if folder=="Ableton Sources" {
            let filename=document.sourceFiles["source.als"]==nil ? "source.adg":"source.als"
            let bytes=try read(filename)
            var context:String?
            if document.sourceFiles["source.alp"] != nil {
                let manifest=try JSONDecoder().decode(AbletonPack.SelectionManifest.self,from:read("pack-manifest.json"))
                guard manifest.packSHA256==document.sourceFiles["source.alp"],manifest.memberSHA256==document.sourceFiles[filename],manifest.memberID.count==64 else{return [:]}
                context=manifest.packSHA256+"/"+manifest.memberID
            }
            let report=try AbletonImport.inspect(bytes,name:document.name,context:context)
            return Dictionary(uniqueKeysWithValues:report.sources.map{($0.id,$0.name)})
        }
        if folder=="Nord Program Sources" {
            let preview=try NordProgram.preview(read("program.uwknord"),archiveID:document.sourceArchiveID)
            return Dictionary(uniqueKeysWithValues:preview.plan.document.sources.filter{$0.role == .instrument}.map{($0.id,$0.name)})
        }
        var origins:[String:String]=[:]
        if document.sourceFiles["concert-manifest.json"] != nil {
            let manifest=try JSONDecoder().decode(MainStageConcert.Manifest.self,from:read("concert-manifest.json"))
            guard manifest.version==1,manifest.channelOrigins.count<=128 else{return [:]};origins=manifest.channelOrigins
        }
        var result:[String:String]=[:]
        for source in document.sources where source.role == .instrument && URL(fileURLWithPath:source.file).pathExtension.lowercased()=="cst" {
            let devices=try MainStagePatch.devices(read(source.file))
            let names=Set(devices.filter(\.isInstrument).compactMap{text($0.pluginState?.presetName)})
            if names.count==1 {result[source.id]=names.first}
            else if let original=origins[source.file] {result[source.id]=file(original)}
            else if !source.file.hasPrefix("scope-") {result[source.id]=file(source.file)}
        }
        return result
    }
}

/// Reads documents as data. Never instantiates archived Objective-C classes,
/// executes MIDI scripts, launches MainStage, or substitutes a synth sound.
enum MainStagePatch {
    /// The document a PSDD record wraps: component identity, a parameter cache and,
    /// for JUCE-based plug-ins, the vendor's own preset bank. Only the wrapper is read;
    /// no plug-in is loaded, no state is applied and no vendor code is executed.
    struct PluginState:Codable,Equatable {
        var presetName:String?
        var componentType:String?
        var componentSubtype:String?
        var manufacturer:String?
        var version:Int?
        var stateBytes:Int
        var stateMagic:String?
        var programCount:Int?
        var identity:String? {
            guard let componentType else{return nil}
            return [componentType,componentSubtype,manufacturer].compactMap{$0}.joined(separator:"/")
        }
        var summary:String {
            var parts:[String]=[]
            if let presetName,presetName != "" {parts.append("preset \"\(presetName)\"")}
            if let programCount,programCount>0 {parts.append("\(programCount)-program bank")}
            parts.append(stateBytes>0 ? "\(stateBytes) bytes" : "no vendor state")
            return parts.joined(separator:", ")
        }
    }
    struct Device:Codable,Equatable {
        var name:String
        var offset:Int
        var byteCount:Int
        var format:String
        /// Saved Audio Unit component identity when the record is a plug-in state.
        var audioUnitType:String? = nil
        var audioUnitSubtype:String? = nil
        var pluginState:PluginState? = nil
        var isInstrument:Bool {
            if let type=audioUnitType ?? pluginState?.componentType {return type=="aumu"}
            let normalized=name.lowercased().filter{$0.isLetter || $0.isNumber}
            return ["exs24","exs","sampler","es2","retrosynth","retrosyn","sculpture","sculpt","alchemy"].contains(normalized)
        }
        var audioUnitIdentity:String? {
            guard let audioUnitType else{return nil}
            guard let audioUnitSubtype else{return audioUnitType}
            return audioUnitType+"/"+audioUnitSubtype
        }
    }
    struct Channel:Codable,Equatable {
        var name:String
        var file:String
        /// CST digest normally; when sourceMetadataFile is present, the digest
        /// belongs to that retained declaration, never to nonexistent CST bytes.
        var sha256:String
        var instruments:[String]
        var devices:[Device]
        var hasMappings:Bool
        var hasMIDIState:Bool
        /// Explicitly identified bus channels never become playable strips.
        var isBus:Bool? = nil
        /// Small scalar preview only; complete metadata remains in data.plist.
        var parameterSummary:[String:String]? = nil
        var isMaster:Bool? = nil
        var unresolvedReason:String? = nil
        var sourceScope:String? = nil
        var sourceMetadataFile:String? = nil
        var originalFileName:String? = nil
        var soundName:String {
            if isBus==true || isMaster==true {return name}
            return ImportedSoundNames.uniqueFile(instruments) ?? thirdPartyAudioUnits.compactMap{ImportedSoundNames.text($0.pluginState?.presetName)}.first ?? ImportedSoundNames.file(originalFileName) ??
                (file.hasPrefix("scope-") ? nil:ImportedSoundNames.file(file)) ?? name
        }
        var nativeInstrumentStatus: String {
            if let unresolvedReason {return "Archive only: "+unresolvedReason}
            if isMaster==true {return "Master/output/metronome context retained; it is not a playable instrument strip."}
            if let family = unsupportedInstrumentFamily {
                return "Archive only: \(family) has no native StageKeys engine. Use an installed compatible AU or retain the source."
            }
            if let unit = thirdPartyAudioUnits.first {
                let identity = unit.audioUnitIdentity.map{" (\($0))"} ?? ""
                // Saved state is MainStage's plug-in blob; an installed Audio Unit alone
                // does not reproduce it, and the saved version may differ from a newer install.
                var base = "Third-party Audio Unit \(unit.name)\(identity): hosted with its saved state when that component is installed. The state is restored, not translated."
                if !instruments.isEmpty {base += " The referenced sampler can be converted, but one layer hosts one instrument, so a converted sampler layer keeps that state in the archive."}
                return unit.pluginState.map{base+" Saved state: \($0.summary)."} ?? base
            }
            return instruments.isEmpty ? "Archive only: no supported sampler reference identified." : "Sampler candidate: original EXS and samples required; processing compatibility must be reviewed."
        }
        var unsupportedInstrumentFamily: String? {
            for device in devices {
                let name = device.name.lowercased().filter { $0.isLetter || $0.isNumber }
                if let family = ["es2":"ES2", "retrosynth":"Retro Synth", "retrosyn":"Retro Synth",
                                 "sculpture":"Sculpture", "sculpt":"Sculpture", "alchemy":"Alchemy"] [name] { return family }
            }
            return nil
        }
        /// Plug-in state records. Their saved state is never translated, so telling the
        /// user which Audio Unit a channel needs is part of the import report.
        var thirdPartyAudioUnits:[Device] { devices.filter{$0.format=="PSDD"} }
        /// A channel can be converted when its sampler can be located or its saved Audio
        /// Unit is installed. Whether the component is actually present is decided later.
        var isConvertible:Bool { isBus != true && isMaster != true && sourceMetadataFile==nil && unresolvedReason==nil && (!instruments.isEmpty || !thirdPartyAudioUnits.isEmpty) }
    }
    struct Report:Codable,Equatable {
        var version=1
        var sourceArchiveID:String?
        var name:String
        var channels:[Channel]
        var blockers:[String]
        var preservedFiles:[String:String]
        var concertSelection:String? = nil
        var complete:Bool {blockers.isEmpty}
    }
    enum Failure:LocalizedError {
        case invalid(String)
        var errorDescription:String? {if case .invalid(let message)=self{return message};return nil}
    }
    /// Channel metadata carries fader/pan/ranges independently of CST bytes.
    /// Include its verified digest and channel filename so edited settings and
    /// identical strips in distinct channels cannot reuse an unrelated sound.
    static func conversionID(_ report:Report,channel:Channel,variant:String)throws->String {
        guard let metadata=report.preservedFiles["data.plist"] else {
            throw Failure.invalid("The source patch has no metadata integrity record. Import it again before converting.")
        }
        let context=digest(Data((metadata+"/"+channel.file).utf8))
        // The sample-content identity combines the EXS map and sample manifest
        // hashes. Hashing that long new token keeps conversion IDs within the
        // library schema's 256-character bound without changing older IDs that
        // used a single 64-character EXS digest.
        let token=variant.count<=64 ? variant:digest(Data(variant.utf8))
        return "mainstage-channel-"+channel.sha256+"-v2-"+context+"-"+token
    }
    static func assembledChannels(_ report:Report,entries:[LibrarySound],selected:Set<Int>?=nil,confirmedEntries:[Int:String]=[:])throws->Patch {
        let channels=report.channels.enumerated().filter{(selected?.contains($0.offset) ?? true) && $0.element.isConvertible}
        guard let archive=report.sourceArchiveID,!channels.isEmpty,channels.count<=15 else {
            throw Failure.invalid("Choose a source patch with 1–15 converted instrument channels. More complex patch routing requires manual setup.")
        }
        var layers:[Layer]=[],notes=["Converted channel strips only. Patch-level buses/sends, tempo, scripts and routing require review; this is not full MainStage topology parity."]
        for (channelIndex,channel) in channels {
            let modernPrefix=try? conversionID(report,channel:channel,variant:"")
            let matches=entries.filter{entry in
                guard entry.id.hasPrefix("mainstage-channel-"+channel.sha256+"-") else{return false}
                let modernMatch=modernPrefix.map{entry.id.hasPrefix($0)} == true
                if let confirmed=confirmedEntries[channelIndex] {
                    // A refused commit cannot rewrite an installed duplicate's
                    // archive ID. Its exact outcome ID plus the current source
                    // metadata/channel prefix provide the required identity.
                    return modernMatch && entry.id==confirmed
                }
                guard entry.sourceArchiveID==archive else{return false}
                return !entry.id.contains("-v2-") || modernMatch
            }
            guard matches.count==1,let entry=matches.first,var layer=entry.layer,
                  let kind=layer.external?.kind,kind == .samplerPreset || kind == .audioUnit else {
                throw Failure.invalid("\(channel.name): convert the channel first and resolve multiple converted versions before assembling this patch.")
            }
            layer.id=UUID()
            let instrumentName=ImportedSoundNames.text(layer.external?.name).flatMap{$0 != channel.name || !ImportedSoundNames.roleLabel($0) ? $0:nil}
            layer.name=instrumentName ?? channel.soundName;layers.append(layer)
            notes += (entry.conversionNotes ?? []).map{channel.name+": "+$0}
        }
        layers += (layers.count..<15).map{_ in Layer.empty()}
        var patch=Patch(name:String(report.name.prefix(180))+" · Converted",layers:layers,snapshots:[])
        patch.conversionNotes=Array((notes+report.blockers).prefix(128)).map{String($0.prefix(2000))}
        var validation=Setlist();validation.patches=[patch];try validation.validate()
        return patch
    }

    /// Uses the existing real parser/converter. Zones remain inside the converted
    /// ExternalSound; only source channel strips produce performance sources.
    static func deconstruction(_ report:Report, entries:[LibrarySound], confirmedEntries:[Int:String]=[:]) throws -> PerformanceDeconstruction.Plan {
        guard let archive=report.sourceArchiveID,UUID(uuidString:archive) != nil,report.channels.count<=128 else {
            throw Failure.invalid("Retain the source patch before preparing its strips.")
        }
        var sources:[PerformanceDeconstruction.Source]=[], definitions:[PerformanceDeconstruction.Definition]=[], layers:[String:Layer]=[:]
        for (index,channel) in report.channels.enumerated() {
            let id=digest(Data(((report.preservedFiles["data.plist"] ?? archive)+"/"+channel.file+"/"+String(index)).utf8))
            var source=PerformanceDeconstruction.Source(id:id,name:channel.soundName,role:channel.isBus == true ? .sharedBus:channel.isMaster == true ? .master:.instrument,
                file:channel.sourceMetadataFile ?? channel.file,sha256:channel.sha256,sampleReferences:channel.instruments,
                status:channel.sourceMetadataFile != nil ? .missingAssets:channel.isConvertible && channel.unsupportedInstrumentFamily==nil ? .missingAssets:.unsupported,
                findings:[channel.nativeInstrumentStatus])
            if channel.hasMappings {source.findings.append("Source controller mappings retained; review their translation.")}
            if channel.hasMIDIState {source.findings.append("Source MIDI routing retained; review its translation.")}
            if channel.isBus == true {
                source.findings=["Shared bus retained in the source archive. Shared routing is unsupported; it is not duplicated onto instrument strips."]
            } else if channel.isMaster == true {
                source.findings=["Master/output/metronome context retained in its original scope; it is not a playable strip or duplicated insert."]
            } else if channel.isConvertible && channel.unsupportedInstrumentFamily==nil {
                do {
                    let patch=try assembledChannels(report,entries:entries,selected:[index],confirmedEntries:confirmedEntries)
                    var layer=patch.layers[0]
                    source.name=layer.name
                    // Stable source mapping during repeated previews. Live edits use
                    // the Layer identity, independently of reusable definitions.
                    let token=id.prefix(32)
                    let uuid=String(token.prefix(8))+"-"+String(token.dropFirst(8).prefix(4))+"-"+String(token.dropFirst(12).prefix(4))+"-"+String(token.dropFirst(16).prefix(4))+"-"+String(token.dropFirst(20))
                    layer.id=UUID(uuidString:uuid)!
                    if let sound=layer.external {
                        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
                        let definitionID=digest(try encoder.encode(sound))
                        if !definitions.contains(where:{$0.id==definitionID}) {definitions.append(.init(id:definitionID,sound:sound))}
                        source.definitionID=definitionID;source.status = .translated
                        source.findings=(patch.conversionNotes ?? []).filter{!report.blockers.contains($0)}
                        layers[id]=layer
                    }
                } catch {source.findings.append(error.localizedDescription)}
            }
            if let scope=channel.sourceScope {source.findings.append("Source hierarchy: "+scope)}
            if var state=layers[id] {
                source.sourceRecord=state.mainStageSource
                state.external=nil;state.pluginState=nil;state.mainStageSource=nil
                source.stripState=state
            }
            source.components=components(for:channel,sourceID:id,layer:layers[id],report:report)
            sources.append(source)
        }
        let document=PerformanceDeconstruction(name:report.name,format:report.concertSelection==nil ? "MainStage patch":"MainStage concert selection",sourceArchiveID:archive,
            sourceFiles:report.preservedFiles,sources:sources,definitions:definitions,findings:report.blockers)
        guard document.valid else {throw Failure.invalid("The deconstruction report exceeds supported metadata bounds.")}
        return .init(document:document,preparedLayers:layers)
    }
    private static func components(for channel:Channel,sourceID:String,layer:Layer?,report:Report)->[PerformanceDeconstruction.Component] {
        typealias C=PerformanceDeconstruction.Component
        typealias Classification=PerformanceDeconstruction.Classification
        let scope:PerformanceDeconstruction.Scope=channel.isBus == true ? .sharedBus:channel.isMaster == true ? .master:.strip
        var result:[C]=[]
        func add(_ key:String,_ name:String,_ kind:PerformanceDeconstruction.ComponentKind,_ classification:Classification,
                 _ detail:String,parameters:[String:String]=[:],effect:AudioEffect?=nil,destination:PerformanceDeconstruction.Destination?=nil,index:Int?=nil,
                 componentScope:PerformanceDeconstruction.Scope?=nil) {
            result.append(C(id:digest(Data((sourceID+"/"+key).utf8)),name:name,kind:kind,scope:componentScope ?? scope,
                            classification:classification,detail:detail,parameters:parameters,effect:effect,destination:destination,sourceEffectIndex:index))
        }
        let sourceFile=channel.sourceMetadataFile ?? channel.file
        if report.preservedFiles[sourceFile]==channel.sha256 {
            let metadata=channel.sourceMetadataFile != nil
            add("archive",metadata ? "Original channel declaration":"Original channel source",.sourceParameters,.preservedExactly,
                metadata ? "Original declaring metadata is retained. The referenced CST is unavailable; no CST bytes or sound were fabricated.":"Original channel bytes are retained; this is data preservation, not sound equivalence.",
                parameters:["file":sourceFile,"sha256":channel.sha256,"referencedChannel":channel.file],destination:.sourceArchive)
        }
        if channel.isBus != true && channel.isMaster != true {
            let classification:Classification
            if channel.sourceMetadataFile != nil {classification = .missingAssets}
            else if channel.unresolvedReason != nil || channel.unsupportedInstrumentFamily != nil {classification = .unsupported}
            else if layer?.external?.kind == .audioUnit || (layer==nil && channel.instruments.isEmpty && !channel.thirdPartyAudioUnits.isEmpty) {classification = .requiresOriginalPlugin}
            else if layer != nil {classification = .approximated}
            else {classification = channel.isConvertible ? .missingAssets:.unsupported}
            let instrumentDetail:String
            if layer?.external?.kind == .audioUnit {
                instrumentDetail="A compatible original Audio Unit is required. Saved plug-in state is hosted, not translated. "+channel.nativeInstrumentStatus
            } else if layer?.external?.kind == .samplerPreset {
                instrumentDetail="A native sampler translation is prepared. Source sound behavior remains unverified; original instrument/sample references are retained."
            } else {instrumentDetail=channel.nativeInstrumentStatus}
            add("instrument","Instrument source",.instrument,classification,instrumentDetail,
                parameters:["references":channel.instruments.joined(separator:", "),"sourceChannelLabel":channel.name,"displayNameIsSourceSound":"true"],destination:layer == nil ? nil:.instrumentDefinition)
        }
        if let layer {
            add("strip","Translated strip settings",.stripSettings,.approximated,"These are the prepared destination settings. Source behavior is not independently verified.",parameters:[
                "keyLow":String(layer.low),"keyHigh":String(layer.high),"transposeSemitones":String(layer.effectiveTranspose),
                "gainAmplitude":String(layer.gain),"pan":String(layer.pan),"muted":String(layer.muted),"blockSustain":String(layer.blockSustain)
            ],destination:.strip)
            if layer.external?.kind == .audioUnit {
                add("sampler","Internal sample mapping",.sampleMapping,.requiresOriginalPlugin,"The plug-in's internal instrument/sample mapping is opaque. Its saved state stays with the original plug-in; no sample zones are invented.",destination:.sourceArchive,componentScope:.instrumentDefinition)
            } else {
                add("sampler","Internal sample mapping",.sampleMapping,.approximated,"Internal groups and velocity regions remain within the reusable instrument definition; they do not become separate strips.",parameters:["groups":String(layer.external?.nativeSampler?.groups.count ?? 0)],destination:.instrumentDefinition,componentScope:.instrumentDefinition)
            }
            add("midi","MIDI processing and mappings",.midi,.approximated,"Only translated mappings are active; source scripts and unrecognized routing remain in the archive.",parameters:["program":(layer.midiProgram ?? MIDIProgram()).kind.rawValue,"enabled":String(layer.midiEffectEnabled),"translatedMacros":String(layer.mainStageSource?.macros.count ?? 0)],destination:.strip)
        } else if channel.hasMappings || channel.hasMIDIState {
            add("midi","MIDI processing and mappings",.midi,.unsupported,"Source MIDI/controller records are retained but are not active without a supported instrument translation.",destination:.sourceArchive)
        }
        if let summary=channel.parameterSummary,!summary.isEmpty {
            add("channel-fields","Source channel scalar fields",.sourceParameters,report.preservedFiles["data.plist"] == nil ? .unsupported:.preservedExactly,"Scalar values are shown as stored, without assuming units. Other metadata remains in the original data.plist.",parameters:summary,destination:.sourceArchive)
        }
        if let retained=layer?.mainStageSource?.retainedShaping,!retained.isEmpty {
            add("shaping","Source envelopes and filters",.sourceParameters,.unsupported,"These source values have unverified units/encodings and were retained, not guessed into destination controls.",parameters:retained,destination:.sourceArchive)
        }
        let record=layer?.mainStageSource
        var used=Set<Int>()
        for (ordinal,device) in channel.devices.enumerated() {
            if device.isInstrument {continue}
            let matched=record.flatMap {record in record.sourceNames.indices.first{!used.contains($0) && record.sourceNames[$0]==device.name}}
            if let record,let index=matched {
                used.insert(index)
                let effect=record.effects[index]
                var destination:PerformanceDeconstruction.Destination = .sourceArchive
                if let start = record.nativeRackStart {
                    if let rack = layer?.importedRack, rack.effects.indices.contains(start + index),
                       rack.effects[start + index].kind == effect.kind { destination = .strip }
                } else if let slot=record.selectedAudio.firstIndex(of:index),let layer,layer.effects.indices.contains(slot),layer.effects[slot].kind==effect.kind {destination = .audioSlot(slot)}
                else if effect.kind==7 && record.effects.firstIndex(where:{$0.kind==7})==index {destination = .equalizer}
                else if effect.kind==6 && record.effects.firstIndex(where:{$0.kind==6})==index {destination = .compressor}
                var parameters:[String:String]=["Retained enabled":String(effect.enabled),"sourceOrder":String(ordinal),"offset":String(device.offset),"byteCount":String(device.byteCount)]
                for descriptor in AudioEffectCatalog.descriptors(for:effect.kind) where descriptor.index<effect.values.count {
                    let value=effect.values[descriptor.index]
                    parameters["Retained "+descriptor.name]=String(format:"%.6g",Double(descriptor.unit == "%" ? value*100:value))+" "+descriptor.unit
                }
                let details=destination == .sourceArchive ? "Retained translation only; no matching destination is active (the processor was omitted or replaced).":"Retained source translation maps to the destination shown. Current prepared strip settings are recorded separately and may include edits. Algorithm/response equivalence is not established."
                add("device/\(ordinal)",device.name,.processor,.approximated,details,parameters:parameters,effect:effect,destination:destination,index:index)
            } else {
                add("device/\(ordinal)",device.name,.processor,device.format=="PSDD" ? .requiresOriginalPlugin:.unsupported,
                    "Original processor state is retained in the source archive; no substitute or duplicated shared insert was created.",
                    parameters:["format":device.format,"offset":String(device.offset),"byteCount":String(device.byteCount)],destination:.sourceArchive)
            }
        }
        add("routing","Mixer routing and sends",.routing,.unsupported,
            channel.isBus == true ? "Shared bus processing remains scoped to this bus. It is not a playable instrument or copied onto individual strips.":"Patch buses, sends and master routing remain in the original patch archive. Shared topology is not reconstructed or flattened.",destination:.sourceArchive)
        return result
    }
    static func digest(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    private static func contained(_ file:URL,in root:URL)->Bool {
        // Foundation may leave /private/tmp unresolved for a missing leaf while
        // resolving its existing root to /tmp. Resolve the parent consistently;
        // read/retention still reject a symbolic-link or nonregular leaf below.
        let parent=file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        return parent.appendingPathComponent(file.lastPathComponent).standardizedFileURL.path.hasPrefix(root.resolvingSymlinksInPath().standardizedFileURL.path+"/")
    }
    static func isMissingFile(_ error:Error)->Bool {
        let value=error as NSError
        return value.domain==NSCocoaErrorDomain && [NSFileNoSuchFileError,NSFileReadNoSuchFileError].contains(value.code)
    }
    static func read(_ file:URL,in root:URL)throws->Data {
        guard contained(file,in:root) else{throw Failure.invalid("A patch reference leaves the selected patch folder.")}
        let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true,(values.fileSize ?? Int.max)<=16_000_000 else{throw Failure.invalid("Invalid or oversized MainStage document.")}
        let data=try Data(contentsOf:file)
        guard data.count<=16_000_000 else{throw Failure.invalid("Oversized MainStage document.")}
        return data
    }
    static func verifiedRead(_ file:URL,in root:URL,sha256:String?)throws->Data {
        let data=try read(file,in:root)
        guard let sha256,digest(data)==sha256 else{throw Failure.invalid("The retained MainStage source changed or has no integrity record. Import the original patch again before converting.")}
        return data
    }
    static func devices(_ data:Data)throws->[Device] {
        guard data.count>=36,data.prefix(4)==Data("OCuA".utf8) else{throw Failure.invalid("Unsupported channel-strip version; original bytes will not be treated as a sampler preset.")}
        let bytes=[UInt8](data)
        func u32(_ start:Int)->Int {(0..<4).reduce(0){$0 | Int(bytes[start+$1]) << ($1*8)}}
        /// Four-character codes are stored little-endian in this container.
        func fourCC(_ start:Int)->String? {
            guard start>=0,start+4<=bytes.count else{return nil}
            let characters=bytes[start..<start+4]
            guard characters.allSatisfy({(32...126).contains($0)}) else{return nil}
            return String(bytes:characters.reversed(),encoding:.ascii)
        }
        func state(in record:Data)->PluginState? {MainStagePatch.pluginState(in:record)}
        // Observed container signatures: GAME is a built-in processor, MELC the sampler
        // host, PSDD a saved Audio Unit. Arbitrary bytes often spell UCuA by accident, so
        // an unknown signature is still skipped rather than reported as a device.
        var found:[Device]=[],position=0
        while position+172<=bytes.count {
            defer{position+=1}
            guard Array(bytes[position..<position+4])==Array("UCuA".utf8) else{continue}
            let start=position+28,size=u32(start)
            guard size>=144,size<=bytes.count-start-8 else{continue}
            guard let signature=String(bytes:bytes[start+140..<start+144],encoding:.ascii),
                  signature=="GAME" || signature=="MELC" || signature=="PSDD" else{continue}
            let nameBytes=bytes[start+128..<start+140].prefix(while:{$0 != 0})
            guard !nameBytes.isEmpty,nameBytes.allSatisfy({(32...126).contains($0)}),let name=String(bytes:nameBytes,encoding:.ascii) else{continue}
            guard found.count<128 else{throw Failure.invalid("Too many channel-strip devices.")}
            let type=signature=="PSDD" ? fourCC(start+144) : nil
            let subtype=signature=="PSDD" ? fourCC(start+148) : nil
            let audioUnit=type?.hasPrefix("au")==true ? type : nil
            var device=Device(name:name,offset:position,byteCount:size+36,format:signature,
                              audioUnitType:audioUnit,audioUnitSubtype:audioUnit == nil ? nil:subtype)
            if signature=="PSDD" {
                device.pluginState=state(in:Data(bytes[position..<min(bytes.count,position+size+36)]))
            }
            found.append(device)
            position=start+size+7
        }
        return found
    }
    static func instrumentReferences(_ data:Data)->[String] {
        // Observed EXS24 records prefix the saved basename with this signature.
        let marker=Data("MELCPMAS1MAS".utf8)
        var names:[String]=[],start=data.startIndex
        while start<data.endIndex,let range=data.range(of:marker,in:start..<data.endIndex) {
            let suffix=data[range.upperBound..<min(data.endIndex,range.upperBound+256)].prefix(while:{$0 != 0})
            if let name=String(data:suffix,encoding:.utf8),name.lowercased().hasSuffix(".exs"),name==URL(fileURLWithPath:name).lastPathComponent {names.append(name)}
            start=range.upperBound
        }
        return Array(Set(names)).sorted()
    }
    /// Host-only sampler state is not included in the referenced EXS file.
    /// Read bounded parameter pairs inside sampler devices, never arbitrary archive bytes.
    static func amplitudeVelocityCurve(_ data:Data,devices:[Device])throws->Int? {
        var curves=Set<Int>()
        let marker=Data("MELCPMAS1MAS".utf8)
        func integer(_ offset:Int)->Int {
            Int(Int32(bitPattern:(0..<4).reduce(UInt32(0)){$0 | UInt32(data[offset+$1]) << ($1*8)}))
        }
        for device in devices where device.format == "MELC" {
            let end=min(data.count,device.offset+device.byteCount)
            var position=device.offset
            while position<end,let range=data.range(of:marker,in:position..<end) {
                position=range.upperBound
                let nameEnd=min(end,range.lowerBound+76)
                let name=data[range.upperBound..<nameEnd].prefix(while:{$0 != 0})
                guard let filename=String(data:name,encoding:.utf8),filename.lowercased().hasSuffix(".exs"),filename==URL(fileURLWithPath:filename).lastPathComponent else{continue}
                var seen=Set<Int>(),offset=range.lowerBound+76
                for _ in 0..<512 {
                    guard offset+8<=end else{break}
                    let key=integer(offset),value=integer(offset+4)
                    guard key>0,key<=0x10000,seen.insert(key).inserted else{break}
                    if key==0x183 {
                        guard (-20...20).contains(value) else{throw Failure.invalid("Sampler amplitude velocity curve exceeds the supported source range.")}
                        curves.insert(value)
                    }
                    offset+=8
                }
            }
        }
        guard curves.count<=1 else{throw Failure.invalid("Conflicting sampler amplitude velocity curves; select a single instrument channel.")}
        return curves.first
    }
    static func findSamplerInstruments(_ names:Set<String>,in folder:URL,limit:Int=100_000,onLimit:((String)->Void)?=nil)throws->[URL] {
        guard !names.isEmpty,names.count<=64 else{throw Failure.invalid("Invalid instrument reference list.")}
        guard let files=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else{throw Failure.invalid("Could not read the selected instrument folder.")}
        var result:[URL]=[],visited=0
        for case let file as URL in files {
            visited+=1
            if visited>limit {
                let reason="Search incomplete: the selected folder contains too many files; choose a narrower instrument/sample folder."
                if let onLimit {onLimit(reason);break}
                throw Failure.invalid(reason)
            }
            if files.level>24{files.skipDescendants();continue}
            let attributes=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            if attributes.isSymbolicLink==true{files.skipDescendants();continue}
            if attributes.isRegularFile==true,file.pathExtension.lowercased()=="exs",names.contains(file.lastPathComponent) {
                result.append(file);guard result.count<=128 else{throw Failure.invalid("Too many duplicate instrument references.")}
            }
        }
        return result
    }
    private static func fourCC(_ value:Int)->String? {
        let bytes=(0..<4).map{UInt8((value >> (24-$0*8)) & 255)}
        guard bytes.allSatisfy({(32...126).contains($0)}) else{return nil}
        return String(bytes:bytes,encoding:.ascii)
    }
    /// The wrapper document itself, bounded. It is the Audio Unit class-info dictionary
    /// MainStage stored, so it can be applied later without being interpreted here.
    static func pluginStateValues(in record:Data)->[String:Any]? {
        let xml=record.range(of:Data("<?xml".utf8)),binary=record.range(of:Data("bplist00".utf8))
        let origins=[xml?.lowerBound,binary?.lowerBound].compactMap{$0}.sorted()
        guard let origin=origins.first else{return nil}
        let end:Data.Index
        if xml?.lowerBound==origin {
            guard let close=record.range(of:Data("</plist>".utf8),in:origin..<record.endIndex)?.upperBound else{return nil}
            end=close
        } else {end=record.endIndex}
        guard end>origin,end-origin<=8_000_000 else{return nil}
        return try? PropertyListSerialization.propertyList(from:record.subdata(in:origin..<end),options:[],format:nil) as? [String:Any]
    }
    /// Persistable form of the stored class info, matching the Audio Unit restore limit.
    static func pluginStateData(in record:Data)->Data? {
        guard let values=pluginStateValues(in:record),
              let data=try? PropertyListSerialization.data(fromPropertyList:values,format:.binary,options:0),
              data.count<=2_000_000 else{return nil}
        return data
    }
    /// Read the plug-in-state wrapper inside a PSDD record. The vendor payload is only
    /// measured and counted; its contents are never interpreted as code or applied.
    static func pluginState(in record:Data)->PluginState? {
        guard let values=pluginStateValues(in:record) else{return nil}
        func number(_ key:String)->Int? {(values[key] as? NSNumber).map{$0.intValue}}
        let vendor=values["jucePluginState"] as? Data
        let magic=vendor.flatMap{payload->String? in
            let head=payload.prefix(4)
            guard head.count==4,head.allSatisfy({(32...126).contains($0)}) else{return nil}
            return String(bytes:head,encoding:.ascii)
        }
        var state=PluginState(presetName:(values["name"] as? String).map{String($0.prefix(200))},
                              componentType:number("type").flatMap(fourCC),
                              componentSubtype:number("subtype").flatMap(fourCC),
                              manufacturer:number("manufacturer").flatMap(fourCC),
                              version:number("version"),stateBytes:vendor?.count ?? 0,
                              stateMagic:magic,programCount:nil)
        if let vendor,magic=="VC2!",vendor.count<=4_000_000 {
            // Count the vendor bank's own records without decoding them. The delimiter
            // check keeps a <programs> wrapper from being counted as a program.
            let payload=vendor.dropFirst(min(9,vendor.count)),needle=Data("<program".utf8)
            var programs=0,offset=payload.startIndex
            while programs<4096,let range=payload.range(of:needle,in:offset..<payload.endIndex) {
                let after=range.upperBound
                let delimiter=after<payload.endIndex ? payload[after] : UInt8(ascii:">")
                if delimiter==UInt8(ascii:" ") || delimiter==UInt8(ascii:">") || delimiter==UInt8(ascii:"/") {programs+=1}
                offset=after
            }
            state.programCount=programs
        }
        return state
    }
    private static func channelParameterSummary(_ channel:[String:Any])->[String:String] {
        var result:[String:String]=[:]
        for key in ["volume","Channel_pan","Channel_isMuted","Channel_filterSustainPedal","Channel_expressionValue"] {
            if let value=channel[key] as? NSNumber {result[key]=value.stringValue}
            else if let value=channel[key] as? String,value.count<=160 {result[key]=value}
        }
        return result
    }
    static func inspect(_ patch:URL)throws->Report {
        guard patch.pathExtension.lowercased()=="patch",(try patch.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])).isDirectory==true,
              (try patch.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true else{throw Failure.invalid("Choose a MainStage .patch folder.")}
        let bytes=try read(patch.appendingPathComponent("data.plist"),in:patch)
        guard let document=try PropertyListSerialization.propertyList(from:bytes,options:[],format:nil) as? [String:Any],
              let channels=document["channels"] as? [[String:Any]],!channels.isEmpty,channels.count<=128 else{throw Failure.invalid("This patch does not contain a supported channel list.")}
        let patchData=document["patch"] as? [String:Any]
        let engine=patchData?["engineNode"] as? [String:Any]
        let authoredName=engine?["name"] as? String ?? patch.deletingPathExtension().lastPathComponent
        guard authoredName.count<=200 else{throw Failure.invalid("The patch name exceeds the supported length.")}
        var result=Report(name:authoredName,channels:[],blockers:[],preservedFiles:["data.plist":digest(bytes)])
        var concertManifest:MainStageConcert.Manifest?
        if let selected=document["StageKeys.concertSelection"] as? String {
            guard selected.count<=1000,let hash=document["StageKeys.concertManifestSHA256"] as? String else{throw Failure.invalid("Invalid concert source manifest reference.")}
            let manifestBytes=try verifiedRead(patch.appendingPathComponent("concert-manifest.json"),in:patch,sha256:hash)
            let manifest=try JSONDecoder().decode(MainStageConcert.Manifest.self,from:manifestBytes)
            guard manifest.version==1,manifest.selection==selected,manifest.files.count<=4096,manifest.channelOrigins.count<=128,manifest.inventory.entries.count<=1024 else{throw Failure.invalid("Invalid concert declaration manifest.")}
            concertManifest=manifest
            result.preservedFiles["concert-manifest.json"]=hash;result.concertSelection=selected
            result.blockers.append("Selected concert performance: "+selected+". Other patches remain alternatives in the retained original concert. Parent patch controls, aliases, shared sends and master processing require separate translation.")
        }
        if document["StageKeys.channelStripOnly"] as? Bool==true {result.blockers.append("Imported channel strip only: parent-patch buses, sends and patch-level MIDI settings were not included in the CST document.")}
        for channel in channels {
            guard let filename=channel["Filename"] as? String,filename==URL(fileURLWithPath:filename).lastPathComponent,filename.lowercased().hasSuffix(".cst") else{throw Failure.invalid("Unsafe or unsupported channel-strip reference.")}
            let name=channel["Channel_name"] as? String ?? filename
            guard name.count<=200 else{throw Failure.invalid("A channel name exceeds the supported length.")}
            let data:Data
            do {data=try read(patch.appendingPathComponent(filename),in:patch)}
            catch where isMissingFile(error) {
                let scope=channel["StageKeys.sourceScope"] as? String
                guard (scope?.count ?? 0)<=1000 else{throw Failure.invalid("Oversized source hierarchy metadata.")}
                var metadataFile="data.plist",metadataHash=digest(bytes)
                if let manifest=concertManifest {
                    guard let scope,let hash=manifest.files[scope+"/data.plist"] else{throw Failure.invalid("Missing original channel declaration in the concert manifest.")}
                    metadataFile="Original.concert/"+scope+"/data.plist"
                    guard metadataFile.count<=1000 else{throw Failure.invalid("Original channel declaration path exceeds the report limit.")}
                    _ = try verifiedRead(patch.appendingPathComponent(metadataFile),in:patch,sha256:hash)
                    metadataHash=hash;result.preservedFiles[metadataFile]=hash
                }
                let reference=concertManifest?.channelOrigins[filename].map{String(URL(fileURLWithPath:$0).lastPathComponent.prefix(240))} ?? filename
                let reason="Missing channel-strip source: "+reference+". Its original declaration is retained; instrument identity and output role cannot be inferred from a numeric channel ID alone."
                result.channels.append(Channel(name:name,file:filename,sha256:metadataHash,instruments:[],devices:[],hasMappings:false,hasMIDIState:channel["MIDITransform"] != nil,isBus:channel["Channel_inputIsBus"] as? Bool,parameterSummary:channelParameterSummary(channel),isMaster:false,unresolvedReason:reason,sourceScope:scope,sourceMetadataFile:metadataFile,originalFileName:concertManifest?.channelOrigins[filename]))
                result.blockers.append(name+": "+reason)
                continue
            }
            var deviceList:[Device]=[]
            do{deviceList=try devices(data)}catch{result.blockers.append("\(name): \(error.localizedDescription)")}
            let instruments=instrumentReferences(data)
            let mappings=data.range(of:Data("MAPlugInParameterMapping".utf8)) != nil || data.range(of:Data("MABaseplateParameterMapping".utf8)) != nil
            let midi=channel["MIDITransform"] != nil
            let master=[88,92,96].contains(channel["Channel_instID"] as? Int ?? -1) && channel["Channel_inputIsBus"] as? Bool != true && instruments.isEmpty && !deviceList.contains(where:{$0.isInstrument})
            let reason=channel["StageKeys.unresolvedReason"] as? String,scope=channel["StageKeys.sourceScope"] as? String
            guard (reason?.count ?? 0)<=2000,(scope?.count ?? 0)<=1000 else{throw Failure.invalid("Oversized source hierarchy metadata.")}
            result.channels.append(Channel(name:name,file:filename,sha256:digest(data),instruments:instruments,devices:deviceList,hasMappings:mappings,hasMIDIState:midi,isBus:channel["Channel_inputIsBus"] as? Bool,parameterSummary:channelParameterSummary(channel),isMaster:master,unresolvedReason:reason,sourceScope:scope,originalFileName:concertManifest?.channelOrigins[filename]))
            if let family=result.channels.last?.unsupportedInstrumentFamily {
                result.blockers.append("\(name): \(family) has no native StageKeys engine; no substitute instrument will be created.")
            }
            let audioUnits=result.channels.last?.thirdPartyAudioUnits ?? []
            if !audioUnits.isEmpty {
                let described=audioUnits.prefix(4).map{unit in
                    unit.name+(unit.audioUnitIdentity.map{" (\($0))"} ?? "")
                }.joined(separator:", ")
                let retained=audioUnits.compactMap{$0.pluginState?.summary}.first.map{" Saved state: \($0)."} ?? ""
                result.blockers.append("\(name): third-party Audio Unit \(described) is not translated; install the same Audio Unit version or retain the source."+retained)
            }
            result.preservedFiles[filename]=digest(data)
            // Retention is lossless; playback translation must be proven separately.
            // Merely finding an EXS filename is not a complete patch conversion.
            result.blockers.append("\(name): proprietary channel-strip parameter/routing translation is not yet verified.")
            if instruments.isEmpty,channel["Channel_inputIsBus"] as? Bool != true {result.blockers.append("\(name): no portable EXS sampler reference was found.")}
            if mappings {result.blockers.append("\(name): Smart Control macro mappings require translation.")}
        }
        return result
    }
    /// Archive all source files byte-for-byte. Paths, hashes, mappings, effects,
    /// MIDI state and unknown records survive, but no incomplete sound is added.
    static func retain(_ patch:URL,to destination:URL)throws->Report {
        if patch.pathExtension.lowercased()=="cst" {
            // A channel strip is a document, not a full patch. Build an explicit
            // metadata wrapper while preserving the actual CST bytes verbatim.
            let bytes=try read(patch,in:patch.deletingLastPathComponent())
            _ = try devices(bytes)
            let staging=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".patch",isDirectory:true)
            try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:true)
            defer{try? FileManager.default.removeItem(at:staging)}
            let name=patch.deletingPathExtension().lastPathComponent
            let document:[String:Any]=["StageKeys.channelStripOnly":true,"patch":["engineNode":["name":name]],"channels":[["Filename":patch.lastPathComponent,"Channel_name":name]]]
            try bytes.write(to:staging.appendingPathComponent(patch.lastPathComponent),options:.atomic)
            try PropertyListSerialization.data(fromPropertyList:document,format:.binary,options:0).write(to:staging.appendingPathComponent("data.plist"),options:.atomic)
            return try retain(staging,to:destination)
        }
        let report=try inspect(patch)
        let manager=FileManager.default
        let root=patch.resolvingSymlinksInPath().standardizedFileURL
        guard !manager.fileExists(atPath:destination.path) else{throw Failure.invalid("The conversion archive already exists.")}
        try manager.createDirectory(at:destination,withIntermediateDirectories:true)
        do {
            let source=destination.appendingPathComponent("Source.patch",isDirectory:true)
            try manager.createDirectory(at:source,withIntermediateDirectories:false)
            guard let enumeration=manager.enumerator(at:root,includingPropertiesForKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey,.fileSizeKey]) else{throw Failure.invalid("Could not read patch files.")}
            var count=0,total=0,audioTotal=0
            for case let file as URL in enumeration {
                count+=1;guard count<=4096,contained(file,in:root) else{throw Failure.invalid("Patch file limit or unsafe reference.")}
                let values=try file.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey,.fileSizeKey])
                guard values.isSymbolicLink != true else{throw Failure.invalid("Symbolic links cannot be archived as patch assets.")}
                let relative=String(file.resolvingSymlinksInPath().standardizedFileURL.path.dropFirst(root.path.count+1)),target=source.appendingPathComponent(relative)
                if values.isDirectory==true {try manager.createDirectory(at:target,withIntermediateDirectories:true)}
                else {
                    try manager.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
                    if ["caf","wav","aif","aiff","flac"].contains(file.pathExtension.lowercased()) {
                        let size=values.fileSize ?? Int.max
                        guard values.isRegularFile==true,size>=0,size<=2_000_000_000,audioTotal<=4_000_000_000-size else{throw Failure.invalid("Bundled sample archive exceeds its 4 GB total / 2 GB file limit.")}
                        audioTotal+=size
                        // Audio assets can be much larger than serialized documents.
                        // Copy and hash streams; never load a whole piano into Data.
                        let before=try AssetDigest.sha256(file)
                        try manager.copyItem(at:file,to:target)
                        guard try AssetDigest.sha256(target)==before,try AssetDigest.sha256(file)==before else{throw Failure.invalid("A bundled sample changed during source retention. Retry the import.")}
                    } else {
                        let data=try read(file,in:root);total+=data.count
                        guard total<=128_000_000 else{throw Failure.invalid("Patch document archive exceeds 128 MB.")}
                        try data.write(to:target,options:.atomic)
                        guard try Data(contentsOf:target)==data else{throw Failure.invalid("Patch archive verification failed.")}
                    }
                }
            }
            for (name,hash) in report.preservedFiles {guard digest(try read(source.appendingPathComponent(name),in:source))==hash else{throw Failure.invalid("Source changed while archiving. Retry the import.")}}
            let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
            try encoder.encode(report).write(to:destination.appendingPathComponent("conversion-report.json"),options:.atomic)
            return report
        }catch{try? manager.removeItem(at:destination);throw error}
    }
}

/// Matches the Audio Unit state a MainStage channel saved against the components
/// installed on this machine. Matching is identity-only: no plug-in is loaded here,
/// and the saved subtype is reported so a version swap is never silent.
enum MainStageAudioUnit {
    struct Match:Equatable {
        var identity:ExternalAUIdentity
        /// Class info in the form `ExternalInstruments` persists and restores.
        var state:Data
        /// False when the installed component has a different subtype than the save.
        var exactSubtype:Bool
        var savedIdentity:String
        var savedVersion:Int?
        var installedVersion:String? {identity.version}
    }
    /// Build the state an installed component would receive. The wrapper is the class
    /// info document MainStage stored, so it is passed through byte-identically.
    static func state(for device:MainStagePatch.Device,in data:Data)->Data? {
        guard device.format=="PSDD" else{return nil}
        let end=min(data.count,device.offset+device.byteCount)
        guard end>device.offset else{return nil}
        return MainStagePatch.pluginStateData(in:data.subdata(in:device.offset..<end))
    }
    /// Prefer an exact component triple; otherwise accept the same type, manufacturer
    /// and display name only when there is a single candidate. A name is not a unique component identity.
    static func match(_ device:MainStagePatch.Device,state:Data,installed:[ExternalAUIdentity])->Match? {
        guard device.format=="PSDD",let saved=device.pluginState,
              let type=saved.componentType.flatMap(code),
              let manufacturer=saved.manufacturer.flatMap(code) else{return nil}
        let subtype=saved.componentSubtype.flatMap(code)
        let family=installed.filter { $0.type==type && $0.manufacturer==manufacturer }
        let identity:ExternalAUIdentity
        if let exact=family.first(where:{$0.subtype==subtype}) {
            // Component identity survives display-name changes between releases.
            identity=exact
        } else {
            let candidates=family.filter{$0.name.caseInsensitiveCompare(device.name) == .orderedSame}
            // Enumeration order is not evidence of a compatible replacement.
            guard candidates.count==1,let only=candidates.first else{return nil}
            identity=only
        }
        let exact=identity.subtype==subtype && identity.type==type && identity.manufacturer==manufacturer
        // The host applies class info only when its component identity matches the
        // installed component, so a version-changed match rewrites those three keys.
        // The vendor payload is preserved byte-for-byte.
        guard let restorable=exact ? state : rewritten(state,identity:identity) else{return nil}
        return Match(identity:identity,state:restorable,exactSubtype:identity.subtype==subtype,
                     savedIdentity:saved.identity ?? device.name,savedVersion:saved.version)
    }
    /// A channel turned into a playable layer. Nothing is loaded or rendered here: the
    /// layer carries the installed component and the class info the rack restores.
    struct Hosted:Equatable {
        var layer:Layer
        var identity:ExternalAUIdentity
        var exactSubtype:Bool
        var notes:[String]
    }
    /// Build the layer that hosts a saved Audio Unit. A plug-in that is not installed,
    /// is unavailable, or whose state cannot be read stays an explicit failure rather
    /// than becoming a silent substitute sound.
    static func hostedLayer(name:String,device:MainStagePatch.Device,state:Data,
                            installed:[ExternalAUIdentity])throws->Hosted {
        guard let match=match(device,state:state,installed:installed) else {
            let identity=device.audioUnitIdentity.map{" (\($0))"} ?? ""
            throw MainStagePatch.Failure.invalid("the saved Audio Unit \(device.name)\(identity) is not installed or cannot be matched unambiguously; install that exact component to host this channel, or retain the source.")
        }
        if let reason=match.identity.unavailableReason {
            throw MainStagePatch.Failure.invalid("\(match.identity.displayName) is installed but unavailable. \(reason)")
        }
        var layer=Layer(name:name,instrument:-1,gain:1)
        layer.external=ExternalSound(kind:.audioUnit,name:device.name,component:match.identity)
        layer.pluginState=match.state
        var notes:[String]=[]
        if let saved=device.pluginState {
            notes.append("hosted \(device.name); restored \(saved.summary).")
        }
        if !match.exactSubtype {
            let installedVersion=match.installedVersion.map{" (\($0))"} ?? ""
            notes.append("the saved component \(match.savedIdentity) differs from the installed \(identityText(match.identity))\(installedVersion); parameters were applied by the plug-in, and values whose meaning changed between versions fall back to its defaults. Verify the sound before performing.")
        }
        return Hosted(layer:layer,identity:match.identity,exactSubtype:match.exactSubtype,notes:notes)
    }
    private static func rewritten(_ state:Data,identity:ExternalAUIdentity)->Data? {
        guard var values=try? PropertyListSerialization.propertyList(from:state,options:[],format:nil) as? [String:Any] else{return nil}
        values["type"]=NSNumber(value:identity.type)
        values["subtype"]=NSNumber(value:identity.subtype)
        values["manufacturer"]=NSNumber(value:identity.manufacturer)
        guard let output=try? PropertyListSerialization.data(fromPropertyList:values,format:.binary,options:0),
              output.count<=2_000_000 else{return nil}
        return output
    }
    /// Readable component identity, so a version change names components the way the
    /// channel strip recorded them instead of printing three decimal numbers.
    static func identityText(_ identity:ExternalAUIdentity)->String {
        [text(identity.type),text(identity.subtype),text(identity.manufacturer)].compactMap{$0}.joined(separator:"/")
    }
    private static func text(_ value:UInt32)->String? {
        let bytes=(0..<4).map{UInt8((value >> (24-$0*8)) & 255)}
        guard bytes.allSatisfy({(32...126).contains($0)}) else{return nil}
        return String(bytes:bytes,encoding:.ascii)
    }
    /// Four-character component codes are stored as their big-endian text value.
    private static func code(_ text:String)->UInt32? {
        let bytes=Array(text.utf8)
        guard bytes.count==4 else{return nil}
        return bytes.reduce(UInt32(0)){($0 << 8) | UInt32($1)}
    }
}

/// Explainable, bounded discovery. Filename collisions with different bytes are
/// never resolved by search order alone. Equivalent copies may be tried against
/// their own sample root without changing the original files.
enum MainStageDiscovery {
    struct Location {var instruments:URL;var samples:URL;var label:String}
    struct Candidate {var file:URL;var samples:URL;var sha256:String;var sampleManifestSHA256:String?=nil;var sampleIssue:String?=nil
        var identity:String? {sampleManifestSHA256.map{sha256+":"+$0}}
    }
    struct Search:Codable,Identifiable {var id:String;var location:String;var detail:String}
    struct Result {var candidates:[String:[Candidate]];var searches:[Search]}
    static func candidate(file:URL,samples:URL)throws->Candidate {
        var result=Candidate(file:file,samples:samples,sha256:try AssetDigest.sha256(file))
        do {result.sampleManifestSHA256=try EXSNative.validateSampleReferences(file,sampleRoot:samples).sha256}
        catch {result.sampleIssue=error.localizedDescription}
        return result
    }
    static func locations(source:URL,retained:URL)->[Location] {
        var values=[Location(instruments:retained,samples:retained,label:"Retained source"),
                    Location(instruments:source.pathExtension.lowercased()=="cst" ? source.deletingLastPathComponent():source,samples:source.pathExtension.lowercased()=="cst" ? source.deletingLastPathComponent():source,label:"Selected source")]
        #if os(macOS)
        let home=FileManager.default.homeDirectoryForCurrentUser
        // MainStage commonly keeps concert-local Sampler Instruments under
        // ~/Music/MainStage, while newer Logic installations use a user library
        // bundle rather than the older Audio Music Apps directory. Search the
        // roots recursively because an EXS may refer to samples beside its
        // concert or elsewhere below the same installed-content root.
        values += [
            Location(instruments:home.appendingPathComponent("Music/MainStage"),samples:home.appendingPathComponent("Music/MainStage"),label:"User MainStage content"),
            Location(instruments:home.appendingPathComponent("Music/Logic Pro Library.bundle"),samples:home.appendingPathComponent("Music/Logic Pro Library.bundle"),label:"User Logic library"),
            Location(instruments:home.appendingPathComponent("Music/Audio Music Apps/Sampler Instruments"),samples:home.appendingPathComponent("Music/Audio Music Apps"),label:"User Audio Music Apps"),
            Location(instruments:URL(fileURLWithPath:"/Library/Application Support/Logic"),samples:URL(fileURLWithPath:"/Library/Application Support/Logic"),label:"System Logic content")
        ]
        #endif
        var seen=Set<String>()
        return values.filter {seen.insert($0.instruments.standardizedFileURL.path+"\n"+$0.samples.standardizedFileURL.path).inserted}
    }
    static func find(_ names:Set<String>,locations:[Location])->Result {
        var result=Result(candidates:[:],searches:[])
        guard !names.isEmpty else{return result}
        for (index,location) in locations.prefix(16).enumerated() {
            let access=location.instruments.startAccessingSecurityScopedResource();defer{if access{location.instruments.stopAccessingSecurityScopedResource()}}
            do {
                var directory:ObjCBool=false
                guard FileManager.default.fileExists(atPath:location.instruments.path,isDirectory:&directory),directory.boolValue else{throw MainStagePatch.Failure.invalid("Location unavailable")}
                var incomplete:String?
                let files=try MainStagePatch.findSamplerInstruments(names,in:location.instruments,onLimit:{incomplete=$0}).sorted{$0.path<$1.path}
                var unreadable=0
                for file in files {
                    guard let candidate=try? candidate(file:file,samples:location.samples) else {unreadable+=1;continue}
                    if !(result.candidates[file.lastPathComponent] ?? []).contains(where:{$0.file.standardizedFileURL==file.standardizedFileURL && $0.samples.standardizedFileURL==location.samples.standardizedFileURL}) {
                        result.candidates[file.lastPathComponent,default:[]].append(candidate)
                    }
                }
                let skipped=(unreadable == 0 ? "":"; \(unreadable) unreadable candidate(s) skipped")+(incomplete.map{"; "+$0} ?? "")
                result.searches.append(Search(id:String(index),location:location.label,detail:"\(location.instruments.path): \(files.count-unreadable) matching instrument(s)\(skipped)"))
            } catch {result.searches.append(Search(id:String(index),location:location.label,detail:"\(location.instruments.path): \(error.localizedDescription)"))}
        }
        return result
    }
}
struct MainStageChannelOutcome:Identifiable,Codable {
    enum State:String,Codable {case pending,prepared,converted,duplicate,needsSamples,unsupported,failed,cancelled
        /// True while the outcome still depends on this batch committing.
        /// A duplicate is already in the catalog and a converted channel is
        /// published, so neither is rewritten by a later failure.
        var awaitingCommit:Bool {self == .pending || self == .prepared}
    }
    var id:Int
    var name:String
    var state:State
    var detail:String
    var soundIDs:[String]=[]
}


/// Common import boundary. Definitions own internal sample zones via the existing
/// ExternalSound/NativeSampler model. Sources represent independently controllable
/// instruments, never individual regions or effect devices. Unsupported shared
/// processing stays scoped to its archived source instead of being flattened.
struct PerformanceDeconstruction: Codable, Equatable {
    enum Role:String,Codable {case instrument,sharedBus,master}
    enum Status:String,Codable {case translated,missingAssets,unsupported}
    enum Classification:String,Codable,CaseIterable {
        case preservedExactly,verifiedEquivalent,approximated,requiresOriginalPlugin,requiresAuthorizedResampling,unsupported,missingAssets
        var title:String {
            switch self {
            case .preservedExactly:return "Preserved exactly"
            case .verifiedEquivalent:return "Verified equivalent translation"
            case .approximated:return "Approximated / unverified translation"
            case .requiresOriginalPlugin:return "Requires original plug-in"
            case .requiresAuthorizedResampling:return "Requires authorized resampling"
            case .unsupported:return "Unsupported"
            case .missingAssets:return "Missing required assets"
            }
        }
    }
    enum Scope:String,Codable {
        case instrumentDefinition,strip,sharedBus,master
        var title:String {
            switch self {
            case .instrumentDefinition:return "Instrument-local"
            case .strip:return "Instrument strip"
            case .sharedBus:return "Shared bus"
            case .master:return "Master"
            }
        }
    }
    enum ComponentKind:String,Codable {case instrument,sampleMapping,stripSettings,midi,processor,routing,sourceParameters}
    enum Destination:Codable,Equatable {
        case instrumentDefinition,strip,equalizer,compressor,audioSlot(Int),rackEffect(Int),sourceArchive
        var title:String {
            switch self {
            case .instrumentDefinition:return "Instrument definition"
            case .strip:return "Strip controls"
            case .equalizer:return "Dedicated EQ"
            case .compressor:return "Dedicated compressor"
            case .audioSlot(let index):return "Audio slot \(index+1)"
            case .rackEffect(let index):return "Rack effect \(index+1)"
            case .sourceArchive:return "Source archive only"
            }
        }
        var valid:Bool {
            switch self {
            case .audioSlot(let index): return (0..<3).contains(index)
            case .rackEffect(let index): return (0..<12).contains(index)
            default: return true
            }
        }
    }
    struct Component:Codable,Equatable,Identifiable {
        var id:String
        var name:String
        var kind:ComponentKind
        var scope:Scope
        var classification:Classification
        var detail:String
        var parameters:[String:String]=[:]
        var effect:AudioEffect?
        var destination:Destination?
        var sourceEffectIndex:Int?
        var evidence:String?
        var valid:Bool {
            id.count==64 && id.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)} && name.count<=200 && detail.count<=4000 &&
            parameters.count<=128 && parameters.allSatisfy{!$0.key.isEmpty && $0.key.count<=100 && $0.value.count<=2000} &&
            (effect?.validate() ?? true) && (destination?.valid ?? true) &&
            (sourceEffectIndex.map{(0..<12).contains($0)} ?? true) && (evidence.map{!$0.isEmpty && $0.count<=2000} ?? true) &&
            (classification != .verifiedEquivalent || evidence != nil)
        }
    }
    struct Definition:Codable,Equatable,Identifiable {var id:String;var sound:ExternalSound}
    struct Source:Codable,Equatable,Identifiable {
        var upstreamSourceIDs:[String]? = nil
        var id:String
        var name:String
        var role:Role
        var file:String
        var sha256:String
        var sampleReferences:[String]
        var status:Status
        var findings:[String]
        var definitionID:String?
        var destinationLayerID:UUID?
        var stripState:Layer?
        var sourceRecord:MainStageSourceRecord?
        var components:[Component]?
        var compatibilityTitle:String {
            components?.first(where:{$0.kind == .instrument})?.classification.title ?? (status == .translated ? "Translated; behavior unverified":status.rawValue)
        }
    }
    /// Explicit native replacement, separate from the unchanged source components.
    struct SharedHallBinding:Codable,Equatable {
        struct Send:Codable,Equatable {
            var sourceID:String
            var level:Float
            var previousRoute:StripAudioRouting?
            var appliedRoute:StripAudioRouting {
                var route=previousRoute ?? StripAudioRouting();route.sharedHallSend=level;return route
            }
        }
        var sourceBusID:String
        var destination="native.largeHall.v1"
        var acknowledgedApproximation:Bool
        var previousReportVersion:Int
        var sends:[Send]
    }
    /// Source review provenance, not a rewrite of original component parameters.
    struct SharedGraphBinding:Codable,Equatable {
        struct Stage:Codable,Equatable {var sourceID:String;var stageID:UUID;var componentIDs:[String]}
        struct Input:Codable,Equatable {var sourceID:String;var busID:String;var level:Float}
        struct Route:Codable,Equatable {
            var sourceID:String
            var previousRoute:StripAudioRouting?
            var appliedRoute:StripAudioRouting {var route=previousRoute ?? StripAudioRouting();route.mainOutput=false;return route}
        }
        var stages:[Stage]
        var inputs:[Input]
        var routes:[Route]
        var previousReportVersion:Int
        var acknowledgedApproximation:Bool
    }
    var reviewedSharedGraph:SharedGraphBinding? = nil
    var reviewableEffectBuses:[Source] {
        guard format=="Nord Stage 4 / OpenNord",version>=4 else{return []}
        return sources.filter{$0.role == .sharedBus && $0.upstreamSourceIDs != nil && $0.components?.contains(where:{$0.kind == .processor && $0.effect != nil})==true}
    }
    private var validSharedGraphBinding:Bool {
        guard let binding=reviewedSharedGraph else{return true}
        guard version==5,reviewedSharedHall==nil,format=="Nord Stage 4 / OpenNord",binding.previousReportVersion==4,binding.acknowledgedApproximation,
              (1...8).contains(binding.stages.count),(1...120).contains(binding.inputs.count),binding.inputs.contains(where:{$0.level>0}),
              Set(binding.stages.map(\.sourceID)).count==binding.stages.count,Set(binding.stages.map(\.stageID)).count==binding.stages.count,
              (1...15).contains(binding.routes.count),Set(binding.routes.map(\.sourceID)).count==binding.routes.count,
              Set(binding.inputs.map{$0.sourceID+":"+$0.busID}).count==binding.inputs.count,
              Set(binding.routes.map(\.sourceID))==Set(binding.inputs.map(\.sourceID)) else{return false}
        let busIDs=Set(binding.stages.map(\.sourceID))
        for stage in binding.stages {
            guard let source=reviewableEffectBuses.first(where:{$0.id==stage.sourceID}),!stage.componentIDs.isEmpty,
                  stage.componentIDs==(source.components ?? []).filter{stage.componentIDs.contains($0.id)}.map(\.id),
                  stage.componentIDs.allSatisfy({id in source.components?.contains{$0.id==id && $0.kind == .processor && $0.effect != nil}==true}),
                  (source.upstreamSourceIDs ?? []).allSatisfy({id in sources.contains{$0.id==id && ($0.role == .instrument || $0.role == .sharedBus)}}) else{return false}
        }
        guard binding.routes.allSatisfy({route in
            sources.contains{$0.id==route.sourceID && $0.role == .instrument && $0.status == .translated} &&
                (route.previousRoute?.valid ?? true) && (route.previousRoute?.sharedHallSend ?? 0)==0
        }),binding.inputs.allSatisfy({input in
            input.level.isFinite && (0...1).contains(input.level) && busIDs.contains(input.busID) &&
                sources.contains{$0.id==input.busID && $0.upstreamSourceIDs?.contains(input.sourceID)==true}
        }) else{return false}
        // Synthetic layer IDs permit structural validation without requiring an
        // instrument to remain selected or installed in a later edited patch.
        let ids=Dictionary(uniqueKeysWithValues:binding.routes.enumerated().map{($0.element.sourceID,UUID(uuidString:String(format:"00000000-0000-4000-8000-%012d",$0.offset+1))!)})
        return reviewedSharedGraphPlan(sourceLayerIDs:ids)?.structurallyValid==true
    }
    func reviewedSharedGraphPlan(sourceLayerIDs:[String:UUID])->SharedProcessingGraphPlan? {
        guard let binding=reviewedSharedGraph else{return nil}
        var stages:[SharedProcessingStage]=[],links:[SharedProcessingGraphPlan.Connection]=[]
        let ids=Dictionary(binding.stages.map{($0.sourceID,$0.stageID)},uniquingKeysWith:{first,_ in first})
        for stage in binding.stages {
            guard let source=sources.first(where:{$0.id==stage.sourceID}) else{return nil}
            let effects=stage.componentIDs.compactMap{id in source.components?.first{$0.id==id}?.effect}
            guard effects.count==stage.componentIDs.count else{return nil}
            let inputs=binding.inputs.filter{$0.busID==source.id}.compactMap{input -> SharedProcessingStage.Input? in
                guard let id=sourceLayerIDs[input.sourceID] else{return nil};return .init(layerID:id,level:input.level)
            }
            for upstream in source.upstreamSourceIDs ?? [] {if let from=ids[upstream] {links.append(.init(fromStageID:from,toStageID:stage.stageID,level:1))}}
            let feedsBus=binding.stages.contains{target in sources.first{$0.id==target.sourceID}?.upstreamSourceIDs?.contains(source.id)==true}
            stages.append(SharedProcessingStage(id:stage.stageID,name:source.name,rack:ImportedRack(effects:effects),returnLevel:1,mainOutput:!feedsBus,inputs:inputs))
        }
        return SharedProcessingGraphPlan(stages:stages,connections:links)
    }
    var reviewedSharedHall:SharedHallBinding? = nil
    var reviewableSharedBuses:[Source] {
        sources.filter {source in
            guard source.role == .sharedBus,source.components?.isEmpty==false else{return false}
            let types=source.components!.compactMap{$0.parameters["trackType"]}
            return types.allSatisfy{$0=="ReturnTrack" || $0=="GroupTrack"}
        }
    }
    private var validSharedHallBinding:Bool {
        guard let binding=reviewedSharedHall else{return true}
        return (3...4).contains(version) && binding.destination=="native.largeHall.v1" && binding.acknowledgedApproximation &&
            (version==4 ? binding.previousReportVersion==4:(2...3).contains(binding.previousReportVersion)) && reviewableSharedBuses.contains{$0.id==binding.sourceBusID} &&
            (1...15).contains(binding.sends.count) && Set(binding.sends.map(\.sourceID)).count==binding.sends.count &&
            binding.sends.contains{$0.level>0} && binding.sends.allSatisfy {send in
                sources.contains{$0.id==send.sourceID && $0.role == .instrument && $0.status == .translated} && send.level.isFinite && (0...1).contains(send.level) && (send.previousRoute?.valid ?? true)
            }
    }
    /// Read-only comparison of import provenance with current document settings.
    /// This does not assert that audio resources are installed or currently running.
    struct SharedHallInputReview:Identifiable {
        enum Assignment {case omitted,removed,unavailable,configured,changed}
        var id:String
        var sourceName:String
        var stripIndex:Int?
        var stripName:String?
        var assignment:Assignment
        var instrumentChanged=false
        var reviewedSend:Float
        var currentRoute:StripAudioRouting?
    }
    func sharedHallInputReviews(in layers:[Layer])->[SharedHallInputReview] {
        guard let binding=reviewedSharedHall else{return []}
        return binding.sends.compactMap {send in
            guard let source=sources.first(where:{$0.id==send.sourceID}) else{return nil}
            var review=SharedHallInputReview(id:source.id,sourceName:source.name,assignment:.omitted,reviewedSend:send.level)
            guard let destination=source.destinationLayerID else{return review}
            guard let index=layers.firstIndex(where:{$0.id==destination}) else{review.assignment = .removed;return review}
            let layer=layers[index];review.stripIndex=index;review.stripName=layer.name
            guard layer.external != nil,layer.midiDestinationID==nil else{review.assignment = .unavailable;return review}
            let original=source.definitionID.flatMap{id in definitions.first{$0.id==id}?.sound}
            review.instrumentChanged=original.map{$0 != layer.external} ?? false
            review.currentRoute=layer.audioRouting
            review.assignment=layer.audioRouting==send.appliedRoute && !review.instrumentChanged ? .configured:.changed
            return review
        }
    }
    /// Uses the same instrument order and explicit selection as Plan.assemble.
    func intendedStripLabel(for sourceID:String,including selection:Set<String>?=nil)->String {
        let selected=sources.filter{$0.role == .instrument && (selection?.contains($0.id) ?? true)}
        guard let index=selected.firstIndex(where:{$0.id==sourceID}) else{return "Omitted; metadata retained"}
        guard index<15 else{return "Exceeds 15-position limit; choose fewer instruments"}
        return "Intended strip \(index+1)"
    }
    private var validSourceTopology:Bool {
        guard sources.count<=128 else{return false}
        let withInputs=sources.filter{$0.upstreamSourceIDs != nil}
        guard version>=4 || withInputs.isEmpty,
              withInputs.reduce(0,{$0+($1.upstreamSourceIDs?.count ?? 0)})<=1024 else{return false}
        let ids=Set(sources.map(\.id))
        guard withInputs.allSatisfy({source in
            let inputs=source.upstreamSourceIDs!
            return source.role != .instrument && inputs.count<=128 && Set(inputs).count==inputs.count &&
                !inputs.contains(source.id) && inputs.allSatisfy{ids.contains($0)}
        }) else{return false}
        // Bounded metadata validation, never run on an audio callback.
        var pending=ids
        while !pending.isEmpty {
            let ready=pending.filter{id in (sources.first{$0.id==id}?.upstreamSourceIDs ?? []).allSatisfy{!pending.contains($0)}}
            guard !ready.isEmpty else{return false};pending.subtract(ready)
        }
        return true
    }
    func sourceRoutingTitle(_ source:Source)->String {
        let section=source.components?.first{$0.kind == .instrument}?.parameters["section"]
        return source.name+(section.map{" · "+$0} ?? "")
    }
    var version=2
    var name:String
    var format:String
    var sourceArchiveID:String
    var sourceFiles:[String:String]
    var sources:[Source]
    var definitions:[Definition]
    var findings:[String]
    var valid:Bool {
        func digest(_ value:String)->Bool {value.count==64 && value.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)}}
        func notes(_ values:[String])->Bool {values.count<=1024 && values.allSatisfy{$0.count<=4000}}
        return (1...5).contains(version) && validSourceTopology && validSharedHallBinding && validSharedGraphBinding && name.count<=200 && format.count<=100 && UUID(uuidString:sourceArchiveID) != nil &&
            sources.count<=128 && sources.reduce(0,{$0+($1.components?.count ?? 0)})<=1024 && definitions.count<=128 && sourceFiles.count<=1024 && notes(findings) &&
            Set(sources.map(\.id)).count==sources.count && Set(definitions.map(\.id)).count==definitions.count &&
            Set(sources.flatMap{$0.components ?? []}.map(\.id)).count==sources.reduce(0,{$0+($1.components?.count ?? 0)}) &&
            Set(sources.compactMap(\.destinationLayerID)).count==sources.compactMap(\.destinationLayerID).count &&
            sourceFiles.allSatisfy{$0.key.count<=1000 && digest($0.value)} &&
            sources.allSatisfy { source in
                (source.status != .translated || source.definitionID != nil) &&
                digest(source.id) && source.name.count<=200 && source.file.count<=1000 && digest(source.sha256) &&
                source.sampleReferences.count<=256 && source.sampleReferences.allSatisfy{$0.count<=1000} && notes(source.findings) &&
                (source.definitionID.map{id in definitions.contains{$0.id==id}} ?? true) &&
                (source.role == .instrument || (source.destinationLayerID==nil && source.stripState==nil && source.definitionID==nil)) &&
                (source.components?.allSatisfy { component in
                    switch source.role {
                    case .instrument:return component.scope == .strip || component.scope == .instrumentDefinition
                    case .sharedBus:return component.scope == .sharedBus && component.destination == .sourceArchive
                    case .master:return component.scope == .master && component.destination == .sourceArchive
                    }
                } ?? true) &&
                (source.sourceRecord?.valid ?? true) &&
                (version != 1 || (source.components==nil && source.stripState==nil && source.sourceRecord==nil)) &&
                (version < 2 || source.components?.isEmpty==false) &&
                (source.components.map{components in components.count<=128 && Set(components.map(\.id)).count==components.count && components.allSatisfy(\.valid)} ?? true) &&
                validStripState(source.stripState)
            } && definitions.allSatisfy { definition in
                guard digest(definition.id),definition.sound.nativeSampler?.valid ?? true else{return false}
                var layer=Layer(name:"Definition validation",instrument:-1,gain:1);layer.external=definition.sound
                var setlist=Setlist();setlist.patches=[Patch(name:"Validation",layers:[layer],snapshots:[])]
                return (try? setlist.validate()) != nil
            }
    }
    private func validStripState(_ state:Layer?)->Bool {
        guard let state else{return true}
        guard state.external==nil,state.pluginState==nil,state.mainStageSource==nil else{return false}
        var setlist=Setlist();setlist.patches=[Patch(name:"Strip state validation",layers:[state],snapshots:[])]
        return (try? setlist.validate()) != nil
    }
    struct Plan {
        var document:PerformanceDeconstruction
        var preparedLayers:[String:Layer]
        func reviewingSharedGraph(components:[String:Set<String>],inputs:[SharedGraphBinding.Input],acknowledgedApproximation:Bool)throws->Plan {
            guard document.valid,document.version==4,document.reviewedSharedGraph==nil,document.reviewedSharedHall==nil,acknowledgedApproximation,
                  (1...8).contains(components.count),!inputs.isEmpty else {
                throw MainStagePatch.Failure.invalid("Select supported Nord bus processors and playable inputs, and acknowledge the native effects and unity bus-routing approximation. Remove any existing reviewed replacement first.")
            }
            var result=self,stages:[SharedGraphBinding.Stage]=[],routes:[SharedGraphBinding.Route]=[]
            for id in components.keys.sorted() {
                guard let source=document.reviewableEffectBuses.first(where:{$0.id==id}),let selected=components[id],!selected.isEmpty else{throw MainStagePatch.Failure.invalid("Each selected bus needs at least one available native processor proposal.")}
                let ordered=(source.components ?? []).filter{selected.contains($0.id)}
                guard ordered.count==selected.count,ordered.allSatisfy({$0.kind == .processor && $0.effect != nil}) else{throw MainStagePatch.Failure.invalid("A selected source processor is unavailable; unsupported effects cannot become invented sound data.")}
                stages.append(.init(sourceID:id,stageID:UUID(),componentIDs:ordered.map(\.id)))
            }
            for id in Set(inputs.map(\.sourceID)).sorted() {
                guard var layer=result.preparedLayers[id],layer.external != nil,layer.midiDestinationID==nil else{throw MainStagePatch.Failure.invalid("Resolve selected inputs before reviewing shared effects. Unresolved instruments stay silent.")}
                let route=SharedGraphBinding.Route(sourceID:id,previousRoute:layer.channelSettings.audioRouting)
                routes.append(route);layer.channelSettings.audioRouting=route.appliedRoute;result.preparedLayers[id]=layer
            }
            result.document.reviewedSharedGraph=SharedGraphBinding(stages:stages,inputs:inputs,routes:routes,previousReportVersion:document.version,acknowledgedApproximation:true)
            result.document.version=5
            guard result.document.valid else{throw MainStagePatch.Failure.invalid("Review needs known feed-forward Nord relationships, valid resolved inputs, and native processor limits. Existing hall sends cannot be combined implicitly.")}
            return result
        }
        func removingSharedGraphReview()throws->Plan {
            guard let binding=document.reviewedSharedGraph else{return self}
            guard document.valid else{throw MainStagePatch.Failure.invalid("Invalid reviewed source report.")}
            var result=self
            for route in binding.routes {
                guard var layer=result.preparedLayers[route.sourceID],layer.channelSettings.audioRouting==route.appliedRoute else{throw MainStagePatch.Failure.invalid("Prepared routing changed after shared-effects review. Those edits were retained; review the source again.")}
                layer.channelSettings.audioRouting=route.previousRoute;result.preparedLayers[route.sourceID]=layer
            }
            result.document.reviewedSharedGraph=nil;result.document.version=binding.previousReportVersion
            return result
        }
        func reviewingSharedHall(sourceBusID:String,sends:[String:Float],acknowledgedApproximation:Bool)throws->Plan {
            guard document.valid,document.version>=2,document.version<=4,document.reviewedSharedHall==nil,document.reviewedSharedGraph==nil,
                  acknowledgedApproximation,document.reviewableSharedBuses.contains(where:{$0.id==sourceBusID}),
                  (1...15).contains(sends.count),sends.values.contains(where:{$0>0}),
                  sends.values.allSatisfy({$0.isFinite && (0...1).contains($0)}) else {
                throw MainStagePatch.Failure.invalid("Choose one retained source bus and 1–15 playable inputs, and acknowledge the native hall approximation. Remove an existing binding before replacing it.")
            }
            // A singleton native destination must never silently combine unrelated
            // source buses or pre-existing manual sends from other inputs.
            guard !preparedLayers.contains(where:{!sends.keys.contains($0.key) && $0.value.audioRouting.sharedHallSend>0}) else {
                throw MainStagePatch.Failure.invalid("Other prepared sounds already use the native hall. Review their routes before assigning a source bus to this shared destination.")
            }
            var result=self,bindings:[SharedHallBinding.Send]=[]
            for id in sends.keys.sorted() {
                guard document.sources.contains(where:{$0.id==id && $0.role == .instrument && $0.status == .translated}),
                      var layer=result.preparedLayers[id],layer.external != nil,layer.midiDestinationID==nil else {
                    throw MainStagePatch.Failure.invalid("Resolve each selected instrument before binding its send. Unresolved sources cannot trigger a fallback sound.")
                }
                let send=SharedHallBinding.Send(sourceID:id,level:sends[id]!,previousRoute:layer.channelSettings.audioRouting)
                layer.channelSettings.audioRouting=send.appliedRoute;result.preparedLayers[id]=layer;bindings.append(send)
            }
            result.document.reviewedSharedHall=SharedHallBinding(sourceBusID:sourceBusID,acknowledgedApproximation:true,previousReportVersion:document.version,sends:bindings)
            result.document.version=max(3,document.version)
            guard result.document.valid else{throw MainStagePatch.Failure.invalid("Invalid reviewed shared hall binding.")}
            return result
        }
        func removingSharedHallReview()throws->Plan {
            guard let binding=document.reviewedSharedHall else{return self}
            guard document.valid else{throw MainStagePatch.Failure.invalid("Invalid reviewed source report.")}
            var result=self
            for send in binding.sends {
                guard var layer=result.preparedLayers[send.sourceID],layer.channelSettings.audioRouting==send.appliedRoute else {
                    throw MainStagePatch.Failure.invalid("A prepared strip's routing changed after review. Keep those edits and review the source again; they were not overwritten.")
                }
                layer.channelSettings.audioRouting=send.previousRoute;result.preparedLayers[send.sourceID]=layer
            }
            result.document.reviewedSharedHall=nil;result.document.version=binding.previousReportVersion
            return result
        }
        /// An explicit selection can omit sources, but the original metadata is
        /// retained. More than fifteen sources is refused without silent truncation.
        func assemble(including selection:Set<String>?=nil)throws->Patch {
            guard document.valid else{throw MainStagePatch.Failure.invalid("Invalid deconstruction report.")}
            // A reviewed report cannot claim sends that were removed or edited in its prepared strips.
            _ = try removingSharedHallReview()
            _ = try removingSharedGraphReview()
            let instruments=document.sources.filter{$0.role == .instrument}
            if let selection, !selection.isSubset(of:Set(instruments.map(\.id))) {throw MainStagePatch.Failure.invalid("Unknown source selection.")}
            let chosen=instruments.filter{selection?.contains($0.id) ?? true}
            guard (1...15).contains(chosen.count) else{throw MainStagePatch.Failure.invalid("Choose 1–15 independent instruments. All source metadata is retained; explicitly omit sources to fit the position limit.")}
            var metadata=document, layers:[Layer]=[]
            for source in chosen {
                var layer=preparedLayers[source.id] ?? Layer(name:source.name,instrument:-1,gain:0)
                layer.id=UUID() // Each imported performance owns distinct strip instances.
                if preparedLayers[source.id]==nil {
                    // Unresolved placeholders cannot trigger a fallback synth.
                    // Their report remains visible, and replacing them is explicit.
                    layer.name=source.name
                }
                metadata.sources[metadata.sources.firstIndex(where:{$0.id==source.id})!].destinationLayerID=layer.id
                layers.append(layer)
            }
            layers += (layers.count..<15).map{_ in Layer.empty()}
            var patch=Patch(name:String(document.name.prefix(180))+" · Imported",layers:layers,snapshots:[])
            patch.deconstruction=metadata
            let sourceLayers=Dictionary(uniqueKeysWithValues:metadata.sources.compactMap{source -> (String,UUID)? in source.destinationLayerID.map{(source.id,$0)}})
            patch.sharedProcessingGraph=document.reviewedSharedGraphPlan(sourceLayerIDs:sourceLayers)
            patch.conversionNotes=[document.reviewedSharedHall == nil ? "Partial reconstruction. Review the retained source/strip report; unresolved sources are silent, and shared processing is not recreated." : "Partial reconstruction with an explicitly reviewed native Large Hall replacement. Source bus effects remain archived and are not sonically equivalent. Unresolved sources are silent."]
            if document.reviewedSharedGraph != nil {patch.conversionNotes=["Partial reconstruction with explicitly selected native shared processors and unity bus routes. Unselected source processors and unsupported parameters remain archived; sonic equivalence is unverified. Omitted instruments do not send audio."]}
            var validation=Setlist();validation.patches=[patch];try validation.validate()
            return patch
        }
    }
}
