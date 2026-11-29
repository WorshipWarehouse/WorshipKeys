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
        let zones:[[String:Any]]=preview.zones.enumerated().map { n,zone in
            let stroke=preview.index.strokes[zone.stroke]
            var value:[String:Any]=["ID":n,"name":"Key \(zone.key)","enabled":true,"waveform":0x10000000+zone.stroke,
                "min key":zone.key,"max key":zone.key,"root key":stroke.root,"min vel":zone.velocityLow,"max vel":zone.velocityHigh,
                "gain":zone.gainDB,"fine tune":zone.fineTuneCents,"pan":0.0,"sample start":0,"sample end":stroke.frames-1,"loop enabled":stroke.loopEnd>stroke.loopStart]
            if stroke.loopEnd>stroke.loopStart {value["loop start"]=stroke.loopStart;value["loop end"]=stroke.loopEnd-1}
            return value
        }
        let prepared = try makePreset(name: preview.name, identity: preview.identity, notes: preview.notes,
            zones: zones, references: references, template: template, preset: preset, samples: samples, cancelled: cancelled)
        complete = true
        return prepared
    }

    static func makePreset(name: String, identity: String, notes: [String], zones: [[String:Any]],
                           references: [String:String], template: [String:Any], preset: URL, samples: URL,
                           cancelled: () -> Bool) throws -> Prepared {
        guard var instrument=template["Instrument"] as? [String:Any],var layer=(instrument["Layers"] as? [[String:Any]])?.first else { throw ExternalInstrumentError.unsupportedFormat }
        layer["ID"]=0;layer["name"]=name;layer["Zones"]=zones;layer["gain"]=0;layer["pan"]=0;layer["min vel"]=1;layer["max vel"]=127
        layer["Filters"]=["ID":0,"enabled":false,"cutoff":20000.0,"resonance":0.0]
        if var lfos=layer["LFOs"] as? [[String:Any]] {for i in lfos.indices {lfos[i]["enabled"]=false};layer["LFOs"]=lfos}
        let envelope=EXSNative.Envelope(attack:0.001,lowVelocityAttack:0.001,decay:0.001,sustain:1,release:0.1)
        EXSNative.applyEnvelope(envelope,group:[UInt8](repeating:0,count:120),to:&layer)
        instrument["Layers"]=[layer];instrument["voice count"]=64
        var state=template;state["Instrument"]=instrument;state["file-references"]=references;state["gain"]=0;state["name"]=name
        let program=NativeSamplerProgram(groups:[.init(name:name,layer:0,low:0,high:127,velocityLow:1,velocityHigh:127,controller:nil)],notes:notes,compactGroups:true,conversionVersion:6,amplitudeEnvelope:envelope)
        guard program.valid else { throw ExternalInstrumentError.unsupportedFormat }
        state["StageKeys.NativeSampler"]=try JSONEncoder().encode(program)
        if cancelled() { throw CancellationError() }
        try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0).write(to:preset,options:.atomic)
        return Prepared(sound:ExternalSound(kind:.samplerPreset,name:name,fileName:preset.lastPathComponent,nativeSampler:program),identity:identity,assets:[preset,samples])
    }

}

/// Consumes data exported by the separately installed OpenNord decoder. No Nord
/// binary layout, lookup tables or synthesis implementation is embedded here.
enum NordProgram {
    static let schema="org.universalworshipkeys.opennord.program.v1"
    static let presetExtensions: Set<String> = ["ns4n", "ns4o", "ns4y"]
    struct Preview {
        let bytes:Data, original:Data, identity:String
        var plan:PerformanceDeconstruction.Plan
        let decoderRevision:String
    }
    private static func fail(_ message:String)throws->Never {throw NordBundle.Failure(reason:message)}
    static func read(_ url:URL)throws->Data {
        do {
            return try RecoverableSessionFile.read(url,limit:16_000_000)
        } catch SetlistLibraryError.unsafeFile {
            try fail("Choose a downloaded .uwknord program report no larger than 16 MB.")
        } catch SetlistLibraryError.oversized {
            try fail("The Nord program report exceeds the 16 MB limit.")
        }
    }
    struct FactoryDependency: Equatable, Decodable {
        let name: String
        let filename: String
    }

    static func factoryDependencies(in bytes: Data) throws -> [FactoryDependency] {
        struct Hints: Decodable { let factoryDependencies: [FactoryDependency]? }
        let hints = try JSONDecoder().decode(Hints.self, from: bytes).factoryDependencies ?? []
        return Array(hints.prefix(16)).filter { hint in
            let file = URL(fileURLWithPath: hint.filename)
            return !hint.name.isEmpty && hint.filename.utf8.count <= 200 && hint.filename == file.lastPathComponent &&
                !hint.filename.contains("\\") && !hint.filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
                ["npno", "nsmp4"].contains(file.pathExtension.lowercased()) &&
                normalizedAssetName(hint.name) == normalizedAssetName(file.deletingPathExtension().lastPathComponent)
        }
    }

    static func matchBundleAsset(reference: String, installed: [String: String]) -> String? {
        let piano = reference.hasPrefix("Nord piano model ")
        guard (piano || reference.hasPrefix("Nord sample ")), let dot = reference.range(of: " · ") else { return nil }
        let name = normalizedAssetName(String(reference[dot.upperBound...]))
        func versionStem(_ name: String) -> String? {
            guard let space = name.lastIndex(of: "_") else { return nil }
            let version = name[name.index(after: space)...].split(separator: ".", omittingEmptySubsequences: false)
            guard version.count == 2, version.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
            return String(name[..<space])
        }
        let matches = installed.compactMap { file, id -> String? in
            let url = URL(fileURLWithPath: file)
            let ext = url.pathExtension.lowercased()
            guard piano ? ext == "npno" : ["nsmp", "nsmp3", "nsmp4"].contains(ext) else { return nil }
            let stem = normalizedAssetName(url.deletingPathExtension().lastPathComponent)
            guard stem == name || (versionStem(name) == nil && versionStem(stem) == name) else { return nil }
            return id
        }
        let unique = Set(matches)
        return unique.count == 1 ? unique.first : nil
    }

    private static func normalizedAssetName(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace || $0 == "_" }).joined(separator: "_").lowercased()
    }

    static func alternateScene(in bytes: Data) throws -> String? {
        let envelope = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        guard let program = envelope?["program"] as? [String: Any], program["kind"] as? String == "program",
              let layers = program["layers"] as? [[String: Any]],
              layers.contains(where: { layer in
                  guard let first = layer["enabled"] as? Bool, let second = layer["enabledSceneII"] as? Bool else { return false }
                  return first != second
              }) else { return nil }
        return program["activeScene"] as? String == "II" ? "I" : "II"
    }

    static func preview(_ bytes:Data,archiveID:String,replacements:[String:String]=[:],entries:[LibrarySound]=[],effects:[String:Set<String>]=[:],sceneOverride:String?=nil)throws->Preview {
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
              let kind=program["kind"] as? String,["program","preset"].contains(kind),let name=program["name"] as? String,!name.isEmpty,name.count<=180,
              let sectionRecords=program["layers"] as? [[String:Any]],(1...7).contains(sectionRecords.count),
              let parameters=envelope["parameters"] as? [[String:Any]],parameters.count<=8192 else {
            try fail("Invalid or unsupported OpenNord program envelope. Re-export with the local decoder tool.")
        }
        let sourceExtension = URL(fileURLWithPath: originalRecord["fileName"] as? String ?? "").pathExtension.lowercased()
        guard kind == "program" || presetExtensions.contains(sourceExtension) else { try fail("Invalid Nord preset source type.") }
        let originalName = kind == "preset" ? "preset." + sourceExtension : "program.ns4p"
        let hash=AssetDigest.sha256(original),envelopeHash=AssetDigest.sha256(bytes)
        let scene = sceneOverride ?? (program["activeScene"] as? String ?? "I")
        guard ["I","II"].contains(scene) else{try fail("Unknown Nord scene; no activation state was guessed.")}
        var sources:[PerformanceDeconstruction.Source]=[],layers:[String:Layer]=[:],definitions:[PerformanceDeconstruction.Definition]=[]
        var identities=Set<String>(),organInputs:[String]=[],rotaryInputs:[String]=[]
        for section in sectionRecords {
            guard let kind=section["kind"] as? String,["piano","organ","synth"].contains(kind),
                  let letter=section["id"] as? String,(kind=="synth" ? ["A","B","C"]:["A","B"]).contains(letter),
                  identities.insert(kind+letter).inserted else{try fail("Invalid or duplicate Nord section identity.")}
            let id=MainStagePatch.digest(Data((hash+"/"+kind+"/"+letter).utf8))
            if kind=="organ" {organInputs.append(id)}
            else if let amp=section["ampSimEq"] as? [String:Any],amp["on"] as? Bool==true,amp["mode"] as? String=="TO ROTARY" {rotaryInputs.append(id)}
            let title=kind.capitalized+" "+letter
            let dependency=kind=="piano" ? section["pianoModelName"] as? String:(section["sample"] as? [String:Any])?["name"] as? String
            let soundName=ImportedSoundNames.text(dependency).flatMap{$0.lowercased()=="unknown" ? nil:$0} ?? ImportedSoundNames.file(originalRecord["fileName"] as? String) ?? name
            var state=Layer(name:soundName,instrument:-1,gain:1)
            let token=String(id.prefix(32))
            let uuid=String(token.prefix(8))+"-"+String(token.dropFirst(8).prefix(4))+"-"+String(token.dropFirst(12).prefix(4))+"-"+String(token.dropFirst(16).prefix(4))+"-"+String(token.dropFirst(20))
            state.id=UUID(uuidString:uuid)!
            var notes=["Nord \(kind) engine/assets are not bundled. Playback requires a compatible local library instrument."]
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
            var source=PerformanceDeconstruction.Source(id:id,name:soundName,role:.instrument,file:originalName,sha256:hash,sampleReferences:refs,status:refs.isEmpty ? .unsupported:.missingAssets,findings:notes)
            var prepared=state
            if let entryID=replacements[id] {
                guard let entry=entries.first(where:{$0.id==entryID}),let sound=entry.sound,
                      geometry.range != nil,volume != nil,!notes.contains(where:{$0.contains("Volume units/range")}),
                      (pan==nil || pan=="0.0"),section["octaveShift"]==nil || (-2...2).contains(section["octaveShift"] as? Int ?? 999) else {
                    try fail("\(title): replacement requires a valid library sound and supported split/level/pan/transpose settings. No source sound was invented.")
                }
                guard entry.sharedProcessing==nil else{try fail("This saved sound includes shared buses. Load it as a standalone strip, or choose its underlying instrument for this replacement; its processing was not discarded.")}
                prepared.name=ImportedSoundNames.text(sound.name) ?? soundName;source.name=prepared.name
                prepared.external=sound;prepared.pluginState=entry.layer?.pluginState
                prepared.channelSettings=entry.layer?.channelSettings ?? ChannelSettings()
                let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
                let definitionID=AssetDigest.sha256(try encoder.encode(sound))
                if !definitions.contains(where:{$0.id==definitionID}) {definitions.append(.init(id:definitionID,sound:sound))}
                source.definitionID=definitionID;source.status = .translated
                source.findings.append("Local library instrument: \(entry.name). Nord synthesis and timbre remain unverified.")
            }
            try add("instrument",title+" instrument",.instrument,prepared.external == nil ? (refs.isEmpty ? .unsupported:.missingAssets):.approximated,
                    prepared.external == nil ? "Original Nord engine/assets are unresolved; no fallback synthesizer or sample was generated.":"Local library instrument. Nord timbre and synthesis behavior remain unverified.",
                    ["section":title,"displayNameIsSourceSound":"true","engine":kind,"source":section["source"] as? String ?? kind,"dependencies":refs.joined(separator:", ")],prepared.external == nil ? .sourceArchive:.instrumentDefinition)
            try add("settings","Section performance settings",.stripSettings,.approximated,
                    "Decoded base level, active-scene activation, octave and sustain policy are recorded. Split translation: "+geometry.note+" Morph assignments remain archive-only.",
                    ["scene":scene,"enabled":enabled.map(String.init) ?? "unknown","volume":volume ?? "unknown","pan":pan ?? "not decoded","kbZones":section["kbZones"] as? String ?? "unknown"],.strip)
            try add("parameters","Original decoded section parameters",.sourceParameters,.preservedExactly,
                    "Decoded parameter values and unknown fields are retained in program.uwknord; original program bytes are retained separately. This is data preservation, not behavior equivalence.",try flattened(section))
            let selected=effects[id] ?? [],orderedKeys=["fxMod1","fxMod2","ampSimEq","comp","delay","reverb"]
            var available=Set<String>(),audioSlot=0
            for key in orderedKeys {
                if let sourceEffect=section[key] as? [String:Any] {
                    let componentID=MainStagePatch.digest(Data((id+"/"+key).utf8))
                    var parameters=try flattened(sourceEffect)
                    if let mapping=correlate(key,sourceEffect) {
                        available.insert(componentID)
                        let active=selected.contains(componentID)
                        var destination:PerformanceDeconstruction.Destination = .sourceArchive
                        if active {
                            if mapping.effect.kind==7 {
                                let values=mapping.effect.values
                                prepared.channelSettings.eqEnabled=mapping.effect.enabled
                                prepared.channelSettings.equalizer=(0..<8).map{index in EQBand(frequency:values[index*3],gain:values[index*3+1],q:values[index*3+2])}
                                destination = .equalizer
                            } else if audioSlot < prepared.effects.count {
                                prepared.effects[audioSlot] = mapping.effect
                                destination = .audioSlot(audioSlot)
                                audioSlot += 1
                            } else {
                                var rack = prepared.importedRack ?? prepared.external?.nativeSampler?.rack ?? ImportedRack()
                                destination = .rackEffect(rack.effects.count)
                                rack.effects.append(mapping.effect)
                                guard rack.validate() else { try fail("The Nord effect chain exceeds the native rack capacity.") }
                                prepared.importedRack = rack
                            }
                        }
                        parameters=try correlatedParameters(sourceEffect,effect:mapping.effect)
                        let detail=(active ? "Applied native approximation. ":"Available native approximation; not selected for playback. ")+mapping.detail+" Original processor order is retained in this report; native dedicated EQ order/response may differ. Morph assignments remain archive-only."
                        try add(key,key,.processor,.approximated,detail,parameters,destination)
                        componentRecords[componentRecords.count-1].effect=mapping.effect
                    } else {
                        try add(key,key,.processor,.unsupported,"Original Nord processor parameters retained. No supported parameter correlation is available; no substitute is activated.",parameters)
                    }
                }
            }
            guard selected.isSubset(of:available) else{try fail("An effect selection is unknown or no longer has a supported parameter correlation. Review the source again.")}
            try add("midi","Morph, controller and MIDI routing",.midi,.unsupported,"Decoded morph/pedal/controller assignments remain in the archive. Only the base sustain policy is applied; external routing, arp and scene switching are not reconstructed.")
            var preparedState=prepared;preparedState.external=nil;preparedState.pluginState=nil
            source.stripState=preparedState;source.components=componentRecords
            sources.append(source);layers[id]=prepared
        }
        guard Set(effects.keys).isSubset(of:Set(sources.map(\.id))) else{try fail("Unknown effect source identity.")}
        guard Set(replacements.keys).isSubset(of:Set(sources.map(\.id))) else{try fail("Unknown replacement source identity.")}
        if let effects=program["organFx"] as? [String:Any],!effects.isEmpty {
            var chain=effects;chain.removeValue(forKey:"rotary")
            var chainID:String?
            if !chain.isEmpty {
                let id=MainStagePatch.digest(Data((hash+"/shared-organ-effects").utf8));chainID=id
                let component=PerformanceDeconstruction.Component(id:MainStagePatch.digest(Data((id+"/effects").utf8)),name:"Shared organ processing",kind:.routing,scope:.sharedBus,classification:.unsupported,detail:"One shared organ chain is retained for the decoded organ sections. It is separate from the downstream rotary and is not duplicated onto instruments. Source topology follows the OpenNord model; native processing is not recreated.",parameters:try flattened(chain),destination:.sourceArchive)
                sources.append(.init(upstreamSourceIDs:organInputs,id:id,name:"Organ shared effects",role:.sharedBus,file:originalName,sha256:hash,sampleReferences:[],status:.unsupported,findings:[component.detail],components:[component]+(try sharedEffectComponents(chain,busID:id))))
            }
            if let rotary=effects["rotary"] as? [String:Any],!rotary.isEmpty {
                let id=MainStagePatch.digest(Data((hash+"/shared-rotary").utf8))
                let mapping=correlate("rotary",rotary)
                let detail="The decoded organ chain and explicitly enabled piano/synth To Rotary assignments feed this separate retained rotary stage. Source topology is not executable native routing or measured hardware equivalence. "+(mapping.map{"Available native shared-stage control proposal; not selected for playback. "+$0.detail} ?? "Original rotary controls are retained; no complete saved-state control correlation is available.")
                let component=PerformanceDeconstruction.Component(id:MainStagePatch.digest(Data((id+"/effects").utf8)),name:"Shared rotary processing",kind:.processor,scope:.sharedBus,classification:mapping==nil ? .unsupported:.approximated,detail:detail,parameters:try correlatedParameters(rotary,effect:mapping?.effect),effect:mapping?.effect,destination:.sourceArchive)
                sources.append(.init(upstreamSourceIDs:(chainID.map{[$0]} ?? organInputs)+rotaryInputs,id:id,name:"Shared rotary",role:.sharedBus,file:originalName,sha256:hash,sampleReferences:[],status:.unsupported,findings:[component.detail],components:[component]))
            }
        }
        let warnings=program["warnings"] as? [String] ?? []
        let document=PerformanceDeconstruction(version:4,name:name,format:"Nord Stage 4 / OpenNord",sourceArchiveID:archiveID,
            sourceFiles:[originalName:hash,"program.uwknord":envelopeHash],sources:sources,definitions:definitions,
            findings:["Decoder: WorshipWarehouse/opennord @ "+revision,"Retained decoded scene "+scene+". Other scenes, shared routing and source DSP remain unverified."]+warnings)
        guard document.valid else{try fail("Nord source report exceeds supported metadata bounds.")}
        return Preview(bytes:bytes,original:original,identity:envelopeHash,plan:.init(document:document,preparedLayers:layers),decoderRevision:revision)
    }
    private static func sharedEffectComponents(_ chain:[String:Any],busID:String)throws->[PerformanceDeconstruction.Component] {
        let keys=["mod1","mod2","ampSimEq","comp","delay","reverb"]
        return try keys.enumerated().compactMap {index,key in
            guard let raw=chain[key] as? [String:Any] else{return nil}
            let mapping=correlate(key=="mod1" ? "fxMod1":key=="mod2" ? "fxMod2":key,raw)
            let detail=mapping.map{"Available native shared-bus control proposal; not selected for playback and never copied onto child strips. "+$0.detail} ?? "Original shared processor retained. No supported control correlation is available; no substitute is activated."
            return PerformanceDeconstruction.Component(id:MainStagePatch.digest(Data((busID+"/processor/"+key).utf8)),name:key,kind:.processor,scope:.sharedBus,classification:mapping==nil ? .unsupported:.approximated,detail:detail,parameters:try correlatedParameters(raw,effect:mapping?.effect),effect:mapping?.effect,destination:.sourceArchive,sourceEffectIndex:index)
        }
    }
    private static func correlatedParameters(_ raw:[String:Any],effect:AudioEffect?)throws->[String:String] {
        var parameters=try flattened(raw)
        guard let effect else{return parameters}
        for descriptor in AudioEffectCatalog.descriptors(for:effect.kind) where descriptor.index<effect.values.count && !(effect.importedDelay != nil && descriptor.index==1) {
            parameters["Native "+descriptor.name]=String(format:"%.6g",Double(effect.values[descriptor.index]))+" "+(descriptor.unit=="%" ? "fraction":descriptor.unit)
        }
        if let timing=effect.importedDelay {
            parameters["Native Left Time"]=String(format:"%.6g s",timing.left)
            parameters["Native Right Time"]=String(format:"%.6g s",timing.right)
            parameters["Native Timing"]="Absolute; native beat subdivision is unused"
        }
        return parameters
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
            for name in preview.plan.document.sourceFiles.keys {
                let data = name == "program.uwknord" ? preview.bytes : preview.original
                let target=destination.appendingPathComponent(name);try data.write(to:target,options:.atomic)
                guard AssetDigest.sha256(try Data(contentsOf:target))==preview.plan.document.sourceFiles[name] else{try fail("Source archive hash verification failed.")}
            }
        } catch {try? manager.removeItem(at:destination);throw error}
    }
}

extension NordProgram {
    struct EffectCorrelation {var effect:AudioEffect;var detail:String}
    /// Explicit independent control correlations, not Nord DSP or calibrated knob laws.
    static func correlate(_ key:String,_ source:[String:Any])->EffectCorrelation? {
        func text(_ key:String)->String? {(source[key] as? [String:Any])?["value"] as? String ?? source[key] as? String}
        func number(_ text:String?,suffix:String="")->Float? {
            guard var text else{return nil};text=text.trimmingCharacters(in:.whitespaces)
            if !suffix.isEmpty {guard text.hasSuffix(suffix) else{return nil};text=String(text.dropLast(suffix.count)).trimmingCharacters(in:.whitespaces)}
            guard let value=Float(text),value.isFinite else{return nil};return value
        }
        func knob(_ key:String)->Float? {guard let value=number(text(key)),(0...10).contains(value) else{return nil};return value/10}
        guard let enabled=source["on"] as? Bool else{return nil}
        var effect:AudioEffect,detail:String
        switch key {
        case "fxMod1","fxMod2":
            guard source["masterClock"] as? Bool != true,let mode=source["mode"] as? String,
                  let amount=knob("amount"),let rate=number(text("rate")) ?? number(text("rate"),suffix:"Hz") else{return nil}
            switch mode {
            case "TREM":
                guard (0.01...20).contains(rate) else{return nil};effect = .factoryDefault(kind:2)
                effect.parameters![0]=amount;effect.parameters![1]=rate;effect.parameters![2]=1
            case "CHOR":
                guard (0...20).contains(rate) else{return nil};effect = .factoryDefault(kind:5)
                effect.parameters![0]=rate;effect.parameters![1]=amount;effect.parameters![2]=0;effect.parameters![3]=0;effect.parameters![4]=1
            case "FLANG":
                guard (0.1...10).contains(rate) else{return nil};effect = .factoryDefault(kind:8)
                effect.parameters![0]=rate;effect.parameters![1]=amount;effect.parameters![2]=0;effect.parameters![3]=1
            default:return nil
            }
            detail="Base rate interpreted as Hz; source Amount 0–10 maps linearly to native depth 0–1. Native mix is 100%, feedback/gain boost are zero where available. This knob law and algorithm are unverified; clock-sync/variation modes are unsupported."
        case "delay":
            guard source["masterClock"] as? Bool==false,let tempo=text("tempo"),
                  let ms=number(tempo.components(separatedBy:" (").first,suffix:"ms"),(1...5334).contains(ms),
                  let mix=knob("mix"),let feedback=knob("feedback"),feedback<=0.95,
                  let pingPong=source["pingPong"] as? Bool else{return nil}
            effect = .factoryDefault(kind:3);effect.parameters![0]=feedback;effect.parameters![2]=20000;effect.parameters![3]=mix
            effect.importedDelay = .init(left:Double(ms)/1000,right:Double(ms)/1000,leftSynced:false,rightSynced:false,pingPong:pingPong)
            detail="Decoded milliseconds map to absolute delay seconds, including ping-pong state. Source Mix/Feedback 0–10 map linearly to 0–1; feedback above native 0.95 is refused rather than clipped. Analog coloration, source filters/feedback effects and exact mix law are not reproduced."
        case "ampSimEq":
            guard source["mode"] as? String=="off",let bass=number(text("bass"),suffix:"dB"),let mid=number(text("mid"),suffix:"dB"),let treble=number(text("treb"),suffix:"dB"),let hz=number(text("freq"),suffix:"Hz"),
                  [bass,mid,treble].allSatisfy({(-24...24).contains($0)}),(20...20000).contains(hz) else{return nil}
            effect = .factoryDefault(kind:7)
            effect.parameters![4]=bass;effect.parameters![12]=hz;effect.parameters![13]=mid;effect.parameters![19]=treble
            detail="EQ-only mode: source bass/mid/treble dB and decoded mid frequency map to native shelf/peak controls. Native shelf frequencies and Q retain StageKeys defaults, not inferred Nord values. Amp models/drive, transfer response and chain position are unverified."
        case "reverb":
            guard let amount=knob("amount"),let type=text("type"),["ROOM","HALL"].contains(type) else{return nil}
            effect = .factoryDefault(kind:13);effect.stageReverbMode=type=="ROOM" ? .room:.hall
            effect.parameters![7]=1-amount;effect.parameters![8]=amount
            detail="An independent native room/hall family is selected. Source Amount 0–10 maps linearly to wet 0–1 and dry 1–0. Size, decay, tone and modulation use native defaults; Nord reverb algorithm, tone switch and wet law are not reproduced."
        case "rotary":
            guard let stopped=source["stop"] as? Bool,let fast=source["fast"] as? Bool,let drive=knob("drive") else{return nil}
            effect = .factoryDefault(kind:14)
            effect.parameters![0]=stopped ? 0:fast ? 2:1;effect.parameters![4]=drive
            detail="Saved Stop/Slow/Fast state maps to native brake/slow/fast. Source Drive 0–10 maps linearly to native drive 0–1; the knob law and saturation are unverified. Native slow/fast RPM, acceleration, microphone geometry and ambience retain native defaults, not inferred Nord values. Stop position and model-specific organ vibrato/chorus remain archive-only."
        default:return nil // Compressor Amount/Response does not supply threshold/ratio/time units.
        }
        effect.enabled=enabled
        guard effect.validate() else{return nil}
        return .init(effect:effect,detail:detail)
    }
}

#if os(macOS)
/// The decoder can suggest exact public catalog basenames. Ignore arbitrary URLs
/// in imported files and allow redirects only within Nord's public hosts.
final class NordFactoryDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    fileprivate static let byteLimit = 512_000_000
    let cancellation: NordNative.Cancellation
    init(cancellation: NordNative.Cancellation) { self.cancellation = cancellation }

    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return ["www.nordkeyboards.com", "assets.nordkeyboards.com"].contains(url.host ?? "")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allowed(request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if cancellation.requested || totalBytesWritten > Self.byteLimit || totalBytesExpectedToWrite > Self.byteLimit {
            downloadTask.cancel()
        }
    }

    static func fetch(_ filename: String, to destination: URL, cancellation: NordNative.Cancellation) async throws {
        let base = URL(string: "https://www.nordkeyboards.com/wt/api/main/v1/file/from_file_name/")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 100
        let session = URLSession(configuration: configuration, delegate: NordFactoryDownload(cancellation: cancellation), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: base.appendingPathComponent(filename))
        defer { try? FileManager.default.removeItem(at: file) }
        guard !cancellation.requested else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, allowed(http.url),
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (44...Self.byteLimit).contains(size) else {
            throw NordBundle.Failure(reason: "Nord's catalog download was unavailable or too large.")
        }
        try FileManager.default.moveItem(at: file, to: destination)
    }
}

/// Opt-in bridge to a locally installed decoder. The app never downloads or
/// bundles it, and an imported file cannot choose the executable.
enum LocalNordProgramDecoder {
    static let environmentKey = "WORSHIP_KEYS_NORD_DECODER"

    static var executable: URL? {
        guard let path = ProcessInfo.processInfo.environment[environmentKey], path.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func decode(_ source: URL, using executable: URL, cancelled: () -> Bool) throws -> Data {
        let original: Data
        do {
            original = try RecoverableSessionFile.read(source, limit: 2_000_000)
        } catch SetlistLibraryError.unsafeFile {
            throw NordBundle.Failure(reason: "Choose a downloaded .ns4p program no larger than 2 MB.")
        }
        guard original.count >= 44, original.prefix(4) == Data("CBIN".utf8) else {
            throw NordBundle.Failure(reason: "This file does not have a Nord Stage 4 program header.")
        }
        if cancelled() { throw CancellationError() }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("uwk-nord-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let input = folder.appendingPathComponent(source.lastPathComponent)
        let output = folder.appendingPathComponent("Decoded.uwknord")
        try original.write(to: input)
        try run(executable, input: input, output: output, cancelled: cancelled)
        let data = try NordProgram.read(output)
        let preview = try NordProgram.preview(data, archiveID: UUID().uuidString)
        guard preview.original == original else {
            throw NordBundle.Failure(reason: "The decoder report did not match the selected program.")
        }
        return data
    }

    private static func run(_ executable: URL, input: URL, output: URL, cancelled: () -> Bool) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = [input.path, output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = input.deletingLastPathComponent()
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 75
        while process.isRunning {
            if cancelled() || ProcessInfo.processInfo.systemUptime >= deadline {
                process.terminate()
                if cancelled() { throw CancellationError() }
                throw NordBundle.Failure(reason: "The local OpenNord decoder did not finish. Try again with a valid Stage 4 program.")
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        guard process.terminationStatus == 0 else {
            throw NordBundle.Failure(reason: "OpenNord could not decode this program. Check that the locally installed decoder supports the file.")
        }
    }

    struct SampleReport: Decodable {
        struct Stroke: Decodable { let index, frames, rate, loopStart, loopEnd: Int }
        struct Zone: Decodable { let stroke, root, low, high, velocityLow, velocityHigh: Int }
        let name, sha256: String
        let strokes: [Stroke]
        let zones: [Zone]
    }

    static func decodeSample(_ input: URL, using executable: URL, destination: URL, template: [String: Any],
                             cancelled: () -> Bool) throws -> (NordNative.Prepared, [String]) {
        let manager = FileManager.default
        let original: Data
        do {
            original = try RecoverableSessionFile.read(input, limit: 128_000_000)
        } catch SetlistLibraryError.unsafeFile {
            throw NordBundle.Failure(reason: "Choose a downloaded Nord sample file no larger than 128 MB.")
        } catch SetlistLibraryError.oversized {
            throw NordBundle.Failure(reason: "This Nord sample exceeds the 128 MB conversion limit.")
        }
        let hash = AssetDigest.sha256(original)
        let token = UUID().uuidString
        let folder = destination.appendingPathComponent(token + "-samples", isDirectory: true)
        let preset = destination.appendingPathComponent(token + ".aupreset")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var committed = false
        defer {
            if !committed {
                try? manager.removeItem(at: folder)
                try? manager.removeItem(at: preset)
            }
        }
        let source = folder.appendingPathComponent("Input." + input.pathExtension.lowercased())
        let manifest = folder.appendingPathComponent("Decoded.json")
        try original.write(to: source)
        try run(executable, input: source, output: manifest, cancelled: cancelled)
        let report = try JSONDecoder().decode(SampleReport.self, from: RecoverableSessionFile.read(manifest, limit: 1_000_000))
        let invalid = NordBundle.Failure(reason: "OpenNord returned incomplete or invalid sample zones.")
        guard report.sha256 == hash, let name = ImportedSoundNames.text(report.name),
              (1...512).contains(report.strokes.count), (1...4096).contains(report.zones.count) else { throw invalid }
        var strokes: [Int: SampleReport.Stroke] = [:]
        var references: [String: String] = [:]
        for stroke in report.strokes {
            if cancelled() { throw CancellationError() }
            guard (0..<512).contains(stroke.index), strokes[stroke.index] == nil, stroke.frames > 0,
                  (8000...96000).contains(stroke.rate), (0...stroke.frames).contains(stroke.loopEnd),
                  (0...stroke.loopEnd).contains(stroke.loopStart) else { throw invalid }
            let url = folder.appendingPathComponent("stroke-\(stroke.index).wav")
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw invalid }
            let file = try AVAudioFile(forReading: url)
            guard file.length == Int64(stroke.frames), file.fileFormat.sampleRate == Double(stroke.rate),
                  (1...2).contains(file.fileFormat.channelCount) else { throw invalid }
            strokes[stroke.index] = stroke
            references["Sample:\(0x10000000 + stroke.index)"] = url.path
        }
        let zones: [[String: Any]] = try report.zones.enumerated().map { index, zone in
            guard let stroke = strokes[zone.stroke], (0...127).contains(zone.low),
                  (zone.low...127).contains(zone.high), (0...127).contains(zone.root),
                  (0...127).contains(zone.velocityLow), (max(1, zone.velocityLow)...127).contains(zone.velocityHigh) else { throw invalid }
            var record: [String: Any] = ["ID": index, "name": "Zone \(index + 1)", "enabled": true,
                "waveform": 0x10000000 + zone.stroke, "min key": zone.low, "max key": zone.high,
                "root key": zone.root, "min vel": max(1, zone.velocityLow), "max vel": zone.velocityHigh,
                "gain": 0.0, "fine tune": 0.0, "pan": 0.0, "sample start": 0, "sample end": stroke.frames - 1,
                "loop enabled": stroke.loopEnd > stroke.loopStart]
            if stroke.loopEnd > stroke.loopStart {
                record["loop start"] = stroke.loopStart
                record["loop end"] = stroke.loopEnd - 1
            }
            return record
        }
        try manager.removeItem(at: source)
        try manager.removeItem(at: manifest)
        let notes = [
            "Converted with the local OpenNord decoder. Source SHA256: " + hash,
            "Translated PCM, key and velocity zones, stroke pitch base and forward loops. One common gain preserves relative stroke levels.",
            "Nord per-note voicing, loop decay, alternate starts, unison, synthesis and source effects are outside this sample translation."
        ]
        let prepared = try NordNative.makePreset(name: name, identity: "nord-sample-" + hash, notes: notes,
            zones: zones, references: references, template: template, preset: preset, samples: folder, cancelled: cancelled)
        committed = true
        return (prepared, notes)
    }

}
#endif
