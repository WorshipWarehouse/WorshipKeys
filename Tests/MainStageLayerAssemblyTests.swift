import Foundation

@main struct MainStageLayerAssemblyTests {
    static func main() throws {
        let archive=UUID().uuidString
        let channels=(0..<2).map{index in MainStagePatch.Channel(name:"Channel \(index)",file:"\(index).cst",sha256:String(repeating:String(index),count:64),instruments:["\(index).exs"],devices:[],hasMappings:true,hasMIDIState:true)}
        let report=MainStagePatch.Report(sourceArchiveID:archive,name:"Source Patch",channels:channels,blockers:["Bus routing requires review"],preservedFiles:[:])
        let entries=channels.enumerated().map{index,channel -> LibrarySound in
            var layer=Layer(name:"Original",instrument:-1,gain:0.23+Float(index)*0.1)
            layer.external=ExternalSound(kind:.samplerPreset,name:"Fixture",fileName:"fixture.aupreset")
            layer.external!.nativeSampler=NativeSamplerProgram(groups:[
                .init(name:"Soft velocity",layer:0,low:0,high:127,velocityLow:1,velocityHigh:63),
                .init(name:"Loud velocity",layer:1,low:0,high:127,velocityLow:64,velocityHigh:127)
            ],notes:[])
            layer.low=index==0 ? 0:48;layer.high=index==0 ? 72:127;layer.transpose=index*12
            layer.pan = -0.3;layer.channelSettings.equalizer[3].gain = -4
            layer.effects[0]=AudioEffect.factoryDefault(kind:13);layer.effects[0].enabled=false
            layer.importedRack=ImportedRack(effects:[AudioEffect.factoryDefault(kind:3)])
            layer.midiProgram=MIDIProgram(kind:.octaveUp)
            return LibrarySound(id:"mainstage-channel-"+channel.sha256+"-fixture",name:channel.name,collection:"My Sounds",sound:layer.external,layer:layer,sourceArchiveID:archive,conversionNotes:["Approximate source processor"])
        }
        let patch=try MainStagePatch.assembledChannels(report,entries:Array(entries.reversed()))
        assert(patch.layers.count==15 && patch.layers.prefix(2).map(\.name)==["Fixture","Fixture"])
        for i in 0..<2 {
            let a=patch.layers[i],b=entries[i].layer!
            assert(a.id != b.id && a.gain==b.gain && a.pan==b.pan && a.effects==b.effects)
            assert(a.low==b.low && a.high==b.high && a.effectiveTranspose==b.effectiveTranspose)
            assert(a.channelSettings==b.channelSettings && a.importedRack==b.importedRack && a.midiProgram==b.midiProgram)
        }
        assert(patch.layers.dropFirst(2).allSatisfy{!$0.loaded})
        let restored=try JSONDecoder().decode(Patch.self,from:JSONEncoder().encode(patch))
        assert(restored.conversionNotes==patch.conversionNotes && restored.conversionNotes!.contains("Bus routing requires review"))
        for invalid in [Array(entries.prefix(1)),entries+[entries[0]]] {
            do {_ = try MainStagePatch.assembledChannels(report,entries:invalid);assertionFailure("Incomplete/ambiguous patch assembled")}catch{}
        }
        // A channel can also be converted by hosting the Audio Unit it saved.
        let hostedChannel=MainStagePatch.Channel(name:"Pad",file:"pad.cst",sha256:String(repeating:"a",count:64),instruments:[],devices:[.init(name:"OB-Xd",offset:0,byteCount:1,format:"PSDD")],hasMappings:false,hasMIDIState:false)
        assert(hostedChannel.isConvertible,"A saved Audio Unit makes a channel convertible")
        let hostedReport=MainStagePatch.Report(sourceArchiveID:archive,name:"Hosted Patch",channels:[hostedChannel],blockers:[],preservedFiles:[:])
        var hostedLayer=Layer(name:"Pad",instrument:-1,gain:1)
        hostedLayer.external=ExternalSound(kind:.audioUnit,name:"OB-Xd",component:ExternalAUIdentity(type:0x61756d75,subtype:0x4f627864,manufacturer:0x44445350,name:"OB-Xd"))
        hostedLayer.pluginState=Data(repeating:7,count:32)
        let hostedEntry=LibrarySound(id:"mainstage-channel-"+hostedChannel.sha256+"-fixture",name:"Pad",collection:"MainStage Patches",sound:hostedLayer.external,layer:hostedLayer,sourceArchiveID:archive,conversionNotes:["hosted OB-Xd"])
        let hostedPatch=try MainStagePatch.assembledChannels(hostedReport,entries:[hostedEntry])
        assert(hostedPatch.layers.first?.external?.kind == .audioUnit && hostedPatch.layers.first?.pluginState==hostedLayer.pluginState,"A hosted Audio Unit must assemble with its saved state")
        do {_ = try MainStagePatch.assembledChannels(hostedReport,entries:[]);assertionFailure("An unconverted Audio Unit channel assembled")}catch{}
        var missing=channels[0];missing.name="Missing";missing.file="missing.cst";missing.sha256=String(repeating:"b",count:64)
        var bus=channels[0];bus.name="Shared reverb";bus.file="bus.cst";bus.isBus=true
        let mixed=MainStagePatch.Report(sourceArchiveID:archive,name:"Mixed",channels:channels+[missing,bus],blockers:["Shared routing is unsupported"],preservedFiles:[:])
        let plan=try MainStagePatch.deconstruction(mixed,entries:entries)
        assert(plan.document.sources.count==4 && plan.preparedLayers.count==2)
        assert(plan.document.definitions[0].sound.nativeSampler!.groups.count==2)
        assert(plan.document.definitions.count==1,"Shared reusable instrument definitions must not duplicate by channel or sample zone")
        assert(plan.document.sources.last?.role == .sharedBus && !bus.isConvertible)
        let imported=try plan.assemble()
        assert(imported.layers.prefix(3).map(\.name)==["Fixture","Fixture","0"])
        assert(imported.layers.prefix(2).allSatisfy(\.loaded) && !imported.layers[2].loaded)
        assert(imported.deconstruction!.sources.last!.destinationLayerID==nil,"A shared effect bus is not a playable strip")
        let secondImport=try plan.assemble()
        assert(Set(imported.layers.map(\.id)).isDisjoint(with:Set(secondImport.layers.map(\.id))),"Repeated imports must create independent strip instances")
        var unsupported=missing;unsupported.devices=[.init(name:"ES2",offset:0,byteCount:0,format:"EFMS")]
        var unsupportedReport=mixed;unsupportedReport.channels=[unsupported]
        let unsupportedPlan=try MainStagePatch.deconstruction(unsupportedReport,entries:entries)
        assert(unsupportedPlan.document.sources[0].status == .unsupported && unsupportedPlan.preparedLayers.isEmpty)
        let reopened=try JSONDecoder().decode(Patch.self,from:JSONEncoder().encode(imported))
        assert(reopened.deconstruction==imported.deconstruction && reopened.layers==imported.layers)
        var edited=reopened;edited.layers[0].gain=0.8;edited.layers[0].muted=true
        assert(edited.layers[1]==reopened.layers[1],"One strip edit must not mutate another")
        let duplicated=imported.duplicate()
        assert(duplicated.deconstruction!.sources[0].destinationLayerID==duplicated.layers[0].id)
        assert(duplicated.layers[0].id != imported.layers[0].id)
        var crowded=mixed;crowded.channels=(0..<16).map{i in var channel=missing;channel.name="Source \(i)";channel.file="\(i).cst";return channel}
        let crowdedPlan=try MainStagePatch.deconstruction(crowded,entries:[])
        do {_ = try crowdedPlan.assemble();assertionFailure("Source limit silently truncated")}catch{}
        let chosen=Set(crowdedPlan.document.sources.prefix(2).map(\.id))
        let selectedPatch=try crowdedPlan.assemble(including:chosen)
        assert(selectedPatch.deconstruction!.sources.count==16 && selectedPatch.deconstruction!.sources.filter{$0.destinationLayerID != nil}.count==2)
        var privateReportSet=Setlist();privateReportSet.patches=[imported]
        let portable = try SetlistSharePackage(source: privateReportSet)
        assert(portable.content.setlist.patches[0].deconstruction == nil)
        assert(portable.content.setlist.patches[0].layers == imported.layers)
        assert(privateReportSet.patches[0].deconstruction != nil)
        var invalid=imported;invalid.deconstruction!.version=999
        var invalidSet=Setlist();invalidSet.patches=[invalid]
        do {try invalidSet.validate();assertionFailure("Future import metadata accepted")}catch{}
        print("PASS: layered conversion preserves source order, effects, bypass, macros/MIDI, gain/EQ and persistent warnings; missing/ambiguous channels rejected")
    }
}
