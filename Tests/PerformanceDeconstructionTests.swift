import Foundation

@main struct PerformanceDeconstructionTests {
    static func main() throws {
        let archive=UUID().uuidString,hash=String(repeating:"a",count:64)
        var gain=AudioEffect.factoryDefault(kind:9);gain.parameters=[-3]
        var chorus=AudioEffect.factoryDefault(kind:5);chorus.parameters![4]=0.3
        let compressor=AudioEffect.factoryDefault(kind:6),eq=AudioEffect.factoryDefault(kind:7)
        func device(_ name:String,_ offset:Int,_ format:String="EFMS")->MainStagePatch.Device {
            .init(name:name,offset:offset,byteCount:64,format:format)
        }
        assert(device("EXS24",0).isInstrument)
        var explicitEffect=device("Sampler",0,"PSDD");explicitEffect.audioUnitType="aufx"
        assert(!explicitEffect.isInstrument,"Explicit effect identity overrides an instrument-like name")
        var explicitInstrument=device("Unknown engine",0,"PSDD");explicitInstrument.audioUnitType="aumu"
        assert(explicitInstrument.isInstrument)
        let channel=MainStagePatch.Channel(name:"Piano",file:"piano.cst",sha256:hash,instruments:["piano.exs"],
            devices:[device("EXS24",0),device("Gain",64),device("Chorus",128),device("Comp",192),device("Chan EQ",256),device("Unknown Reverb",320),device("Vendor FX",384,"PSDD")],hasMappings:true,hasMIDIState:true,
            parameterSummary:["volume":"1509949440"])
        var record=MainStageSourceRecord.empty
        record.effects=[gain,chorus,compressor,eq];record.sourceNames=["Gain","Chorus","Comp","Chan EQ"]
        record.effectNotes=Array(repeating:["Independent response remains unverified"],count:4)
        record.selectedAudio=[1];record.retainedShaping=["Channel_filterCutoff":"123 raw"]
        var layer=Layer(name:"Piano",instrument:-1,gain:0.6)
        layer.low=24;layer.high=96;layer.pan = -0.2;layer.blockSustain=true
        layer.external=ExternalSound(kind:.samplerPreset,name:"Synthetic piano",fileName:"piano.aupreset")
        layer.mainStageSource=record;layer.effects[0]=chorus
        layer.pluginState=Data([1,2,3]) // Deliberately excluded from report snapshots.
        let entry=LibrarySound(id:"mainstage-channel-"+hash+"-synthetic",name:"Piano",collection:"Fixtures",sound:layer.external,layer:layer,sourceArchiveID:archive)
        var bus=channel;bus.name="Shared reverb";bus.file="bus.cst";bus.isBus=true;bus.devices=[device("Vendor FX",0,"PSDD")]
        let report=MainStagePatch.Report(sourceArchiveID:archive,name:"Components",channels:[channel,bus],blockers:[],preservedFiles:["data.plist":String(repeating:"b",count:64),"piano.cst":hash,"bus.cst":hash])
        let plan=try MainStagePatch.deconstruction(report,entries:[entry]),document=plan.document
        assert(document.version==2 && document.valid)
        let source=document.sources[0],components=source.components!
        assert(source.stripState?.low==24 && source.stripState?.high==96 && source.stripState?.pan == -0.2)
        assert(source.stripState?.external==nil && source.stripState?.pluginState==nil && source.stripState?.mainStageSource==nil)
        assert(source.sourceRecord==record,"Reuse and retain the existing source mapping record")
        assert(components.first{$0.kind == .instrument}?.classification == .approximated)
        assert(!components.contains{$0.name=="EXS24" && $0.kind == .processor},"A sampler engine is not an audio-effect instance")
        let chorusRow=components.first{$0.name=="Chorus"}!
        assert(chorusRow.scope == .strip && chorusRow.destination == .audioSlot(0) && chorusRow.sourceEffectIndex==1)
        let mix=chorusRow.parameters["Retained Mix"]!
        assert(mix.hasSuffix(" %") && abs(Float(mix.split(separator:" ")[0])!-30)<0.0001,"Normalized fractions must not be mislabeled as percent")
        assert(components.first{$0.name=="Gain"}?.destination == .sourceArchive)
        assert(components.first{$0.name=="Comp"}?.destination == .compressor)
        assert(components.first{$0.name=="Chan EQ"}?.destination == .equalizer)
        assert(components.first{$0.name=="Unknown Reverb"}?.classification == .unsupported)
        assert(components.first{$0.name=="Vendor FX"}?.classification == .requiresOriginalPlugin)
        assert(components.first{$0.name=="Source envelopes and filters"}?.parameters["Channel_filterCutoff"]=="123 raw")
        assert(document.sources[1].components!.allSatisfy{$0.scope == .sharedBus && $0.destination == .sourceArchive},"A shared bus cannot become duplicated strip inserts")
        let repeated=try MainStagePatch.deconstruction(report,entries:[entry])
        assert(repeated.document.sources[0].components!.map(\.id)==components.map(\.id),"Component identities must be stable during repeated previews")
        var edited=entry;edited.layer!.effects[0]=gain
        let changed=try MainStagePatch.deconstruction(report,entries:[edited])
        assert(changed.document.sources[0].components!.first{$0.name=="Chorus"}?.destination == .sourceArchive,"An edited destination must not falsely claim to run the original processor")
        let patch=try plan.assemble()
        let reopened=try JSONDecoder().decode(Patch.self,from:JSONEncoder().encode(patch))
        assert(reopened.deconstruction==patch.deconstruction,"All component scopes, settings and classification must survive reopening")
        var hostedLayer=layer
        hostedLayer.external=ExternalSound(kind:.audioUnit,name:"Synthetic AU",component:ExternalAUIdentity(type:0x61756d75,subtype:0x74657374,manufacturer:0x74657374,name:"Synthetic AU"))
        var hostedEntry=entry;hostedEntry.layer=hostedLayer;hostedEntry.sound=hostedLayer.external
        let hosted=try MainStagePatch.deconstruction(report,entries:[hostedEntry])
        assert(hosted.document.sources[0].components!.first{$0.kind == .instrument}?.classification == .requiresOriginalPlugin)
        assert(hosted.document.sources[0].components!.first{$0.kind == .sampleMapping}?.classification == .requiresOriginalPlugin,"Opaque AU state is not a recovered sampler map")
        var invalid=document
        invalid.sources[0].components![0].classification = .verifiedEquivalent
        assert(!invalid.valid,"Verified equivalence cannot lack an evidence reference")
        invalid=document;invalid.sources[1].components![0].scope = .strip
        assert(!invalid.valid,"Cross-scope shared-bus corruption must be refused")
        invalid=document;invalid.sources[0].components![0].destination = .audioSlot(3)
        assert(!invalid.valid,"Only three visible effect slots exist")
        invalid=document;invalid.sources[0].components![1].id=invalid.sources[0].components![0].id
        assert(!invalid.valid,"Duplicate processor identities must be refused")
        var legacy=document;legacy.version=1
        for i in legacy.sources.indices {legacy.sources[i].components=nil;legacy.sources[i].stripState=nil;legacy.sources[i].sourceRecord=nil}
        let old=try JSONDecoder().decode(PerformanceDeconstruction.self,from:JSONEncoder().encode(legacy))
        assert(old.valid && old.sources[0].components==nil,"Legacy reports must remain readable without inventing classifications")
        assert(Set(PerformanceDeconstruction.Classification.allCases.map(\.rawValue)).count==7)
        print("PASS: classified instrument/processor/source/routing components, dedicated/visible destinations, percent units, shared scopes, stable IDs, edited mappings, private-state exclusion and legacy report round-trip")
    }
}
