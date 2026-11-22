import Foundation
import AVFoundation

/// Conversion stays outside the audio callback. Only the tiny Apple template
/// acquisition touches AVAudioUnitSampler, on the main thread.
enum NordNative {
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        func cancel() { lock.lock(); stopped = true; lock.unlock() }
        var requested: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    }
    struct Preview {
        let name, identity: String
        let index: NordPiano.Index
        let zones: [NordPiano.Zone]
        let notes: [String]
        var sourceVersion: String {
            "Content revision \(index.report.contentVersion) · container \(index.report.generation) · stream 0x"+String(index.report.streamVersion,radix:16)
        }
        var minimumAssetBytes: Int {
            pcmBytes + Set(zones.map(\.stroke)).count * 44
        }
        var targetEligibility: String {
            "Mac: experimental native attack-only conversion. Personal-pack export is eligible subject to content permission, the 2 GB pack limit and destination capacity. iPad/iPhone playback has not been verified."
        }
        var pcmBytes: Int {
            Set(zones.map(\.stroke)).reduce(0) { $0 + index.strokes[$1].frames * index.report.channels * 2 }
        }
    }
    struct Prepared {
        let sound: ExternalSound
        let identity: String
        let assets: [URL]
    }
    static func preview(_ data: Data) throws -> Preview {
        let index = try NordPiano.index(data)
        let gain = Int(Int8(bitPattern: data[0x2c + 0x40c]))
        let zones = try NordPiano.zones(index, libraryGain: gain)
        let banks = Dictionary(grouping:index.strokes,by: \.bank).mapValues(\.count)
        let notes = [
            "Experimental Nord attack-only conversion: \(Set(zones.map(\.stroke)).count) recordings, \(index.report.coveredKeys) keys, \(index.report.channels) channel(s), 35002 Hz PCM. Original source SHA256: \(AssetDigest.sha256(data)).",
            "Velocity layer switching uses the measured Electro 5 Touch 0 approximation (about ±2 MIDI velocities). Other Nord touch curves and continuous velocity loudness are not reproduced.",
            "Not translated: \(banks[1,default:0]) pedal-resonance recordings, \(banks[2,default:0]) release recordings, other banks \(banks.filter{$0.key > 2}.values.reduce(0,+)); Nord decay ladders, note-off fades, damper range, sympathetic resonance, effects and crossfades. Native sustain and a fixed 100 ms release replace source pedal/release behavior.",
            "Root/key mapping, stored PCM, stereo, bounded sustain loops, per-key tuning (0.7 cents/unit estimate), and version-specific trim are translated. Loop interpolation, output gain, dynamics and tone require hardware comparison; Nord sonic parity is not established.",
            "Private user input only. No factory sounds are bundled or uploaded. Content transfer rights are not established by conversion; personal pack export requires your authorization."
        ]
        return Preview(name:index.report.name,identity:"nord-"+AssetDigest.sha256(data),index:index,zones:zones,notes:notes)
    }
    static func wav(_ pcm: [Int16], channels: Int) -> Data {
        var data = Data()
        func text(_ s:String) { data.append(contentsOf:s.utf8) }
        func u16(_ x:UInt16) { data.append(UInt8(x&255));data.append(UInt8(x>>8)) }
        func u32(_ x:UInt32) { u16(UInt16(x&65535));u16(UInt16(x>>16)) }
        text("RIFF");u32(UInt32(36+pcm.count*2));text("WAVEfmt ");u32(16);u16(1);u16(UInt16(channels))
        u32(UInt32(NordPiano.sampleRate));u32(UInt32(NordPiano.sampleRate*channels*2));u16(UInt16(channels*2));u16(16)
        text("data");u32(UInt32(pcm.count*2));for sample in pcm { u16(UInt16(bitPattern:sample)) };return data
    }
    static func template() throws -> [String:Any] {
        precondition(Thread.isMainThread)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer { try? FileManager.default.removeItem(at:temporary) }
        try wav([Int16](repeating:0,count:256),channels:1).write(to:temporary)
        let sampler=AVAudioUnitSampler();try sampler.loadAudioFiles(at:[temporary])
        guard let state=sampler.auAudioUnit.fullStateForDocument else { throw ExternalInstrumentError.unsupportedFormat }
        return state
    }
    /// Creates uniquely owned, unreferenced assets. Any error/cancellation rolls
    /// them back; caller commits the catalog only after the entire candidate is ready.
    static func prepare(_ data: Data, preview: Preview, library: URL, template: [String:Any],
                        cancelled: () -> Bool = { false }) throws -> Prepared {
        let manager=FileManager.default, identity=UUID().uuidString
        let samples=library.appendingPathComponent(identity+"-samples",isDirectory:true)
        let preset=library.appendingPathComponent(identity+".aupreset")
        var complete=false
        defer { if !complete {try? manager.removeItem(at:preset);try? manager.removeItem(at:samples)} }
        guard preview.identity == "nord-"+AssetDigest.sha256(data) else { throw NordPiano.DecodeFailure(reason:"Preview does not match the selected source.") }
        try manager.createDirectory(at:samples,withIntermediateDirectories:false)
        var references:[String:String]=[:]
        for i in Set(preview.zones.map(\.stroke)).sorted() {
            if cancelled() { throw CancellationError() }
            let pcm=try NordPiano.decode(data,stroke:preview.index.strokes[i],channels:preview.index.report.channels,cancelled:cancelled)
            let file=samples.appendingPathComponent("stroke-\(i).wav")
            try wav(pcm,channels:preview.index.report.channels).write(to:file,options:.atomic)
            references["Sample:\(0x10000000+i)"]=file.path
        }
        guard var instrument=template["Instrument"] as? [String:Any],var layer=(instrument["Layers"] as? [[String:Any]])?.first else { throw ExternalInstrumentError.unsupportedFormat }
        let zones:[[String:Any]]=preview.zones.enumerated().map { n,zone in
            let stroke=preview.index.strokes[zone.stroke]
            var value:[String:Any]=["ID":n,"name":"Key \(zone.key)","enabled":true,"waveform":0x10000000+zone.stroke,
                "min key":zone.key,"max key":zone.key,"root key":stroke.root,"min vel":zone.velocityLow,"max vel":zone.velocityHigh,
                "gain":zone.gainDB,"fine tune":zone.fineTuneCents,"pan":0.0,"sample start":0,"sample end":stroke.frames-1,"loop enabled":stroke.loopEnd>stroke.loopStart]
            if stroke.loopEnd>stroke.loopStart {value["loop start"]=stroke.loopStart;value["loop end"]=stroke.loopEnd-1}
            return value
        }
        layer["ID"]=0;layer["name"]=preview.name;layer["Zones"]=zones;layer["gain"]=0;layer["pan"]=0;layer["min vel"]=1;layer["max vel"]=127
        layer["Filters"]=["ID":0,"enabled":false,"cutoff":20000.0,"resonance":0.0]
        if var lfos=layer["LFOs"] as? [[String:Any]] {for i in lfos.indices {lfos[i]["enabled"]=false};layer["LFOs"]=lfos}
        let envelope=EXSNative.Envelope(attack:0.001,lowVelocityAttack:0.001,decay:0.001,sustain:1,release:0.1)
        EXSNative.applyEnvelope(envelope,group:[UInt8](repeating:0,count:120),to:&layer)
        instrument["Layers"]=[layer];instrument["voice count"]=64
        var state=template;state["Instrument"]=instrument;state["file-references"]=references;state["gain"]=0;state["name"]=preview.name
        let program=NativeSamplerProgram(groups:[.init(name:preview.name,layer:0,low:0,high:127,velocityLow:1,velocityHigh:127,controller:nil)],notes:preview.notes,compactGroups:true,conversionVersion:6,amplitudeEnvelope:envelope)
        guard program.valid else { throw ExternalInstrumentError.unsupportedFormat }
        state["StageKeys.NativeSampler"]=try JSONEncoder().encode(program)
        if cancelled() { throw CancellationError() }
        try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0).write(to:preset,options:.atomic)
        complete=true
        return Prepared(sound:ExternalSound(kind:.samplerPreset,name:preview.name,fileName:preset.lastPathComponent,nativeSampler:program),identity:preview.identity,assets:[preset,samples])
    }
}

/// Consumes data exported by the separately installed OpenNord decoder. No Nord
/// binary layout, lookup tables or synthesis implementation is embedded here.
enum NordProgram {
    static let schema="org.universalworshipkeys.opennord.program.v1"
    struct Preview {
        let bytes:Data, original:Data, identity:String
        let plan:PerformanceDeconstruction.Plan
        let decoderRevision:String
    }
    private static func fail(_ message:String)throws->Never {throw NordBundle.Failure(reason:message)}
    static func read(_ url:URL)throws->Data {try RecoverableSessionFile.read(url,limit:16_000_000)}
    static func preview(_ bytes:Data,archiveID:String,replacements:[String:String]=[:],entries:[LibrarySound]=[])throws->Preview {
        guard bytes.count<=16_000_000,
              let envelope=try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              envelope["schema"] as? String==schema,envelope["model"] as? String=="ns4",
              let decoder=envelope["decoder"] as? [String:Any],decoder["repository"] as? String=="WorshipWarehouse/opennord",
              decoder["license"] as? String=="AGPL-3.0-or-later",let revision=decoder["revision"] as? String,
              revision.utf8.count==40,revision.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
              let originalRecord=envelope["source"] as? [String:Any],let encoded=originalRecord["bytes"] as? String,
              encoded.count<=2_700_000,let original=Data(base64Encoded:encoded),(44...2_000_000).contains(original.count),original.prefix(4)==Data("CBIN".utf8),
              originalRecord["sha256"] as? String==AssetDigest.sha256(original),
              let program=envelope["program"] as? [String:Any],program["parsed"] as? Bool==true,
              program["kind"] as? String=="program",let name=program["name"] as? String,!name.isEmpty,name.count<=180,
              let sectionRecords=program["layers"] as? [[String:Any]],(1...7).contains(sectionRecords.count),
              let parameters=envelope["parameters"] as? [[String:Any]],parameters.count<=8192 else {
            try fail("Invalid or unsupported OpenNord program envelope. Re-export with the local decoder tool.")
        }
        let hash=AssetDigest.sha256(original),envelopeHash=AssetDigest.sha256(bytes)
        let scene=program["activeScene"] as? String ?? "I"
        guard ["I","II"].contains(scene) else{try fail("Unknown Nord scene; no activation state was guessed.")}
        var sources:[PerformanceDeconstruction.Source]=[],layers:[String:Layer]=[:],definitions:[PerformanceDeconstruction.Definition]=[]
        var identities=Set<String>()
        for section in sectionRecords {
            guard let kind=section["kind"] as? String,["piano","organ","synth"].contains(kind),
                  let letter=section["id"] as? String,(kind=="synth" ? ["A","B","C"]:["A","B"]).contains(letter),
                  identities.insert(kind+letter).inserted else{try fail("Invalid or duplicate Nord section identity.")}
            let id=MainStagePatch.digest(Data((hash+"/"+kind+"/"+letter).utf8))
            let title=kind.capitalized+" "+letter
            var state=Layer(name:title,instrument:-1,gain:1)
            let token=String(id.prefix(32))
            let uuid=String(token.prefix(8))+"-"+String(token.dropFirst(8).prefix(4))+"-"+String(token.dropFirst(12).prefix(4))+"-"+String(token.dropFirst(16).prefix(4))+"-"+String(token.dropFirst(20))
            state.id=UUID(uuidString:uuid)!
            var notes=["Nord \(kind) engine/assets are not bundled. This source is silent until an authorized replacement is explicitly chosen."]
            var componentRecords:[PerformanceDeconstruction.Component]=[]
            func add(_ key:String,_ name:String,_ componentKind:PerformanceDeconstruction.ComponentKind,
                     _ classification:PerformanceDeconstruction.Classification,_ detail:String,
                     _ values:[String:String]=[:],_ destination:PerformanceDeconstruction.Destination = .sourceArchive) throws {
                let row=PerformanceDeconstruction.Component(id:MainStagePatch.digest(Data((id+"/"+key).utf8)),name:name,kind:componentKind,scope:.strip,classification:classification,detail:detail,parameters:values,destination:destination)
                guard row.valid else{try fail("Decoded Nord component metadata exceeds supported bounds.")};componentRecords.append(row)
            }
            let enabledKey=scene=="II" ? "enabledSceneII":"enabled"
            let enabled=section[enabledKey] as? Bool
            state.muted=enabled != true
            if enabled==nil {notes.append("Active-scene activation was not decoded; source starts muted.")}
            if let octave=section["octaveShift"] as? Int,(-2...2).contains(octave) {state.octave=octave}
            else if section["octaveShift"] != nil {notes.append("Octave shift is outside the destination range and remains archive-only.")}
            if let sustain=section["sustainPedal"] as? Bool {state.blockSustain = !sustain}
            let volume=(section["volume"] as? [String:Any])?["value"] as? String
            if let volume,volume.hasSuffix(" dB"),let db=Float(volume.dropLast(3)),db.isFinite,(-120...0).contains(db) {state.gain=pow(10,db/20)}
            else if volume=="-inf dB" || volume=="-∞ dB" {state.gain=0}
            else {notes.append("Volume units/range are unresolved; replacement playback is not admitted.")}
            let geometry=try keyRange(section,parameters:parameters)
            if let range=geometry.range {state.low=range.lowerBound;state.high=range.upperBound}
            else {notes.append(geometry.note)}
            let pan=(section["pan"] as? [String:Any])?["value"] as? String
            if let pan,pan != "0.0" {notes.append("Nord pan scaling is unverified; retained source pan is not guessed into a native control.")}
            let refs: [String]
            if kind=="piano",let model=section["pianoModelId"] as? NSNumber {refs=["Nord piano model "+model.stringValue+" · "+(section["pianoModelName"] as? String ?? "Unknown") ]}
            else if section["source"] as? String=="samples",let sample=section["sample"] as? [String:Any],let model=sample["id"] as? NSNumber {refs=["Nord sample "+model.stringValue+" · "+(sample["name"] as? String ?? "Unknown")]}
            else {refs=[]}
            var source=PerformanceDeconstruction.Source(id:id,name:title,role:.instrument,file:"program.ns4p",sha256:hash,sampleReferences:refs,status:refs.isEmpty ? .unsupported:.missingAssets,findings:notes)
            var prepared=state
            if let entryID=replacements[id] {
                guard let entry=entries.first(where:{$0.id==entryID}),let sound=entry.sound,
                      geometry.range != nil,volume != nil,!notes.contains(where:{$0.contains("Volume units/range")}),
                      (pan==nil || pan=="0.0"),section["octaveShift"]==nil || (-2...2).contains(section["octaveShift"] as? Int ?? 999) else {
                    try fail("\(title): replacement requires a valid library sound and supported split/level/pan/transpose settings. No source sound was invented.")
                }
                prepared.external=sound;prepared.pluginState=entry.layer?.pluginState
                prepared.channelSettings=entry.layer?.channelSettings ?? ChannelSettings()
                let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
                let definitionID=AssetDigest.sha256(try encoder.encode(sound))
                if !definitions.contains(where:{$0.id==definitionID}) {definitions.append(.init(id:definitionID,sound:sound))}
                source.definitionID=definitionID;source.status = .translated
                source.findings.append("Explicit replacement: \(entry.name). This is a user-selected substitute, not a reconstruction of the Nord engine or its timbre.")
            }
            try add("instrument",title+" instrument",.instrument,prepared.external == nil ? (refs.isEmpty ? .unsupported:.missingAssets):.approximated,
                    prepared.external == nil ? "Original Nord engine/assets are unresolved; no fallback synthesizer or sample was generated.":"Explicit authorized library replacement. Nord timbre and synthesis behavior are not reproduced.",
                    ["engine":kind,"source":section["source"] as? String ?? kind,"dependencies":refs.joined(separator:", ")],prepared.external == nil ? .sourceArchive:.instrumentDefinition)
            try add("settings","Section performance settings",.stripSettings,.approximated,
                    "Decoded base level, active-scene activation, octave and sustain policy are recorded. Split translation: "+geometry.note+" Morph assignments remain archive-only.",
                    ["scene":scene,"enabled":enabled.map(String.init) ?? "unknown","volume":volume ?? "unknown","pan":pan ?? "not decoded","kbZones":section["kbZones"] as? String ?? "unknown"],.strip)
            try add("parameters","Original decoded section parameters",.sourceParameters,.preservedExactly,
                    "Decoded parameter values and unknown fields are retained in program.uwknord; original program bytes are retained separately. This is data preservation, not behavior equivalence.",try flattened(section))
            for key in ["fxMod1","fxMod2","ampSimEq","comp","delay","reverb"] {
                if let effect=section[key] as? [String:Any] {
                    try add(key,key,.processor,.unsupported,"Section-local Nord effect parameters are retained. No native algorithm or unit mapping is claimed or activated.",try flattened(effect))
                }
            }
            try add("midi","Morph, controller and MIDI routing",.midi,.unsupported,"Decoded morph/pedal/controller assignments remain in the archive. Only the base sustain policy is applied; external routing, arp and scene switching are not reconstructed.")
            source.stripState=state;source.components=componentRecords
            sources.append(source);layers[id]=prepared
        }
        guard Set(replacements.keys).isSubset(of:Set(sources.map(\.id))) else{try fail("Unknown replacement source identity.")}
        if let effects=program["organFx"] as? [String:Any],!effects.isEmpty {
            let id=MainStagePatch.digest(Data((hash+"/shared-organ-effects").utf8))
            let component=PerformanceDeconstruction.Component(id:MainStagePatch.digest(Data((id+"/effects").utf8)),name:"Shared organ processing",kind:.processor,scope:.sharedBus,classification:.unsupported,detail:"One shared organ chain is retained; it is not duplicated onto Organ A and B.",parameters:try flattened(effects),destination:.sourceArchive)
            sources.append(.init(id:id,name:"Organ shared effects",role:.sharedBus,file:"program.ns4p",sha256:hash,sampleReferences:[],status:.unsupported,findings:[component.detail],components:[component]))
        }
        let warnings=program["warnings"] as? [String] ?? []
        let document=PerformanceDeconstruction(name:name,format:"Nord Stage 4 / OpenNord",sourceArchiveID:archiveID,
            sourceFiles:["program.ns4p":hash,"program.uwknord":envelopeHash],sources:sources,definitions:definitions,
            findings:["Decoder: WorshipWarehouse/opennord @ "+revision,"Retained decoded scene "+scene+". Other scenes, shared routing and source DSP remain unverified."]+warnings)
        guard document.valid else{try fail("Nord source report exceeds supported metadata bounds.")}
        return Preview(bytes:bytes,original:original,identity:envelopeHash,plan:.init(document:document,preparedLayers:layers),decoderRevision:revision)
    }
    private static func flattened(_ object:[String:Any])throws->[String:String] {
        var result:[String:String]=[:],omitted=0
        func visit(_ value:Any,_ path:String,_ depth:Int)throws {
            guard depth<12,path.count<=100 else{try fail("Decoded source parameter structure exceeds display bounds; original input is unchanged.")}
            if let dictionary=value as? [String:Any] {for key in dictionary.keys.sorted(){try visit(dictionary[key]!,path.isEmpty ? key:path+"."+key,depth+1)}}
            else if let array=value as? [Any] {for (index,item) in array.enumerated(){try visit(item,path+"[\(index)]",depth+1)}}
            else {
                guard result.count<127 else{omitted+=1;return}
                let string:String
                if let number=value as? NSNumber,CFGetTypeID(number)==CFBooleanGetTypeID() {string=number.boolValue ? "true":"false"}
                else {string=value is NSNull ? "null":String(describing:value)}
                guard string.count<=2000 else{try fail("Decoded source parameter exceeds display bounds.")};result[path]=string
            }
        }
        try visit(object,"",0)
        if omitted>0 {result["Additional retained parameters"]="\(omitted) more fields remain in the original program.uwknord archive; this is a bounded preview."}
        return result
    }
    private static func keyRange(_ section:[String:Any],parameters:[[String:Any]])throws->(range:ClosedRange<Int>?,note:String) {
        func display(_ name:String)->String? {
            let matches=parameters.filter{$0["group"] as? String=="m" && $0["baseName"] as? String==name && $0["morph"] as? Bool != true}
            return matches.count==1 ? matches[0]["display"] as? String:nil
        }
        guard let mask=section["kbZones"] as? String,mask.count==4,mask.allSatisfy({$0=="1" || $0=="o"}) else{return (nil,"Unknown key-zone mask retained; no full-range replacement was assumed.")}
        if display("split on/off")=="off" || mask=="1111" {return (0...127,"Full keyboard (split off or every zone assigned).")}
        guard display("split on/off")=="on" else{return (nil,"Global split activation was not decoded.")}
        var points:[Int]=[]
        for pair in ["1-2","2-3","3-4"] {
            let prefix="KB zones "+pair+" split point"
            guard display(prefix+" on/off")=="on",display(prefix+" Xfade")=="none",let note=display(prefix),let value=midiNote(note) else {
                return (nil,"Partial split topology or crossfade remains archive-only; no approximate range is activated.")
            }
            points.append(value)
        }
        guard points[0]<points[1],points[1]<points[2] else{return (nil,"Nonascending split points remain archive-only.")}
        let selected=Array(mask).enumerated().filter{$0.element=="1"}.map(\.offset)
        guard let first=selected.first,let last=selected.last,selected.count==last-first+1 else{return (nil,"Disjoint or empty zone assignment cannot be represented by one contiguous strip range.")}
        let low=first==0 ? 0:points[first-1],high=last==3 ? 127:points[last]-1
        return (low...high,"Contiguous hard split \(low)–\(high); note labels use MIDI C4=60. Hardware split-boundary verification remains pending.")
    }
    private static func midiNote(_ note:String)->Int? {
        let letters:[Character:Int]=["C":0,"D":2,"E":4,"F":5,"G":7,"A":9,"B":11]
        guard let first=note.first,let pitch=letters[first] else{return nil}
        var tail=String(note.dropFirst()),adjustment=0
        if tail.hasPrefix("#") {adjustment=1;tail.removeFirst()}
        else if tail.hasPrefix("b") {adjustment = -1;tail.removeFirst()}
        guard let octave=Int(tail),(-1...9).contains(octave) else{return nil}
        let value=12*(octave+1)+pitch+adjustment
        return (1...127).contains(value) ? value:nil
    }
    static func retain(_ preview:Preview,to destination:URL)throws {
        let manager=FileManager.default
        guard !manager.fileExists(atPath:destination.path) else{try fail("Source archive already exists; nothing overwritten.")}
        try manager.createDirectory(at:destination,withIntermediateDirectories:true)
        do {
            for (name,data) in [("program.ns4p",preview.original),("program.uwknord",preview.bytes)] {
                let target=destination.appendingPathComponent(name);try data.write(to:target,options:.atomic)
                guard AssetDigest.sha256(try Data(contentsOf:target))==preview.plan.document.sourceFiles[name] else{try fail("Source archive hash verification failed.")}
            }
        } catch {try? manager.removeItem(at:destination);throw error}
    }
}
