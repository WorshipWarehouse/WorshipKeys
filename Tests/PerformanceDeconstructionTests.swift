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
        // One retained bus, two independent inputs, one explicit native replacement.
        var pair=plan
        var second=source;second.id=String(repeating:"c",count:64);second.name="Another actual source name"
        for i in second.components!.indices {second.components![i].id=String(format:"%064x",i+1)}
        pair.document.sources.append(second)
        assert(pair.document.valid)
        var secondLayer=layer;secondLayer.name=second.name;secondLayer.gain=0.35
        pair.preparedLayers[second.id]=secondLayer
        assert(pair.document.intendedStripLabel(for:source.id)=="Intended strip 1")
        assert(pair.document.intendedStripLabel(for:second.id)=="Intended strip 2")
        assert(pair.document.intendedStripLabel(for:source.id,including:[second.id])=="Omitted; metadata retained")
        assert(pair.document.intendedStripLabel(for:second.id,including:[second.id])=="Intended strip 1")
        var many=pair.document
        for index in 0..<14 {var extra=second;extra.id=String(format:"%064x",index+100);for component in extra.components!.indices {extra.components![component].id=AssetDigest.sha256(Data("extra-\(index)-\(component)".utf8))};many.sources.append(extra)}
        assert(many.valid)
        assert(many.intendedStripLabel(for:many.sources.last!.id)=="Exceeds 15-position limit; choose fewer instruments")
        assert(many.intendedStripLabel(for:many.sources.last!.id,including:[many.sources.last!.id])=="Intended strip 1")
        var topology=pair.document;topology.version=4;topology.sources[1].upstreamSourceIDs=[source.id,second.id]
        assert(topology.valid)
        let decodedTopology=try JSONDecoder().decode(PerformanceDeconstruction.self,from:JSONEncoder().encode(topology))
        assert(decodedTopology==topology && decodedTopology.sources[1].upstreamSourceIDs==[source.id,second.id])
        var brokenTopology=topology;brokenTopology.version=2;assert(!brokenTopology.valid,"Old report versions cannot silently hold new topology semantics")
        brokenTopology=topology;brokenTopology.sources[1].upstreamSourceIDs=["unknown"];assert(!brokenTopology.valid)
        brokenTopology=topology;brokenTopology.sources[1].upstreamSourceIDs=[source.id,source.id];assert(!brokenTopology.valid)
        brokenTopology=topology;brokenTopology.sources[1].upstreamSourceIDs=[brokenTopology.sources[1].id];assert(!brokenTopology.valid)
        brokenTopology=topology;brokenTopology.sources[0].upstreamSourceIDs=[second.id];assert(!brokenTopology.valid,"Instrument definitions cannot masquerade as shared buses")
        var anotherBus=topology.sources[1];anotherBus.id=String(repeating:"d",count:64)
        for i in anotherBus.components!.indices {anotherBus.components![i].id=String(format:"%064x",i+300)}
        anotherBus.upstreamSourceIDs=[topology.sources[1].id]
        brokenTopology=topology;brokenTopology.sources.append(anotherBus);assert(brokenTopology.valid)
        brokenTopology.sources[1].upstreamSourceIDs=[anotherBus.id];assert(!brokenTopology.valid,"Cyclic interpreted source topology must not be accepted as a feed-forward graph")
        var oversizedTopology=topology
        for index in 0..<126 {
            var extra=topology.sources[1];extra.id=String(format:"%064x",index+4000);extra.upstreamSourceIDs=[]
            for component in extra.components!.indices {extra.components![component].id=AssetDigest.sha256(Data("oversized-\(index)-\(component)".utf8))}
            oversizedTopology.sources.append(extra)
        }
        assert(oversizedTopology.sources.count==129 && !oversizedTopology.valid,"Source count is bounded before the topology walk")
        let busID=document.sources[1].id
        let sends:[String:Float]=[source.id:0.2,second.id:0.4]
        func refused(_ action:()throws->Void) {
            do {try action();assertionFailure("Invalid shared routing was admitted")} catch {}
        }
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:sends,acknowledgedApproximation:false)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:source.id,sends:sends,acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:[source.id:Float.nan],acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:[source.id:1.1],acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:[busID:0.2],acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:[:],acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:[source.id:0],acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:[source.id:-0.1],acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:["unknown":0.2],acknowledgedApproximation:true)}
        refused {_ = try pair.reviewingSharedHall(sourceBusID:busID,sends:Dictionary(uniqueKeysWithValues:(0..<16).map{("source-\($0)",Float(0.2))}),acknowledgedApproximation:true)}
        var unresolved=pair;unresolved.document.sources[0].status = .missingAssets
        refused {_ = try unresolved.reviewingSharedHall(sourceBusID:busID,sends:sends,acknowledgedApproximation:true)}
        var midiOnly=pair;midiOnly.preparedLayers[source.id]!.midiDestinationID=1
        refused {_ = try midiOnly.reviewingSharedHall(sourceBusID:busID,sends:sends,acknowledgedApproximation:true)}
        let topologyPlan=PerformanceDeconstruction.Plan(document:topology,preparedLayers:pair.preparedLayers)
        let topologyBound=try topologyPlan.reviewingSharedHall(sourceBusID:busID,sends:sends,acknowledgedApproximation:true)
        assert(topologyBound.document.version==4 && topologyBound.document.valid && topologyBound.document.sources==topology.sources)
        let restoredTopology=try topologyBound.removingSharedHallReview()
        assert(restoredTopology.document==topology,"Native replacement review must never erase original source edges")
        var badReviewVersion=topologyBound.document;badReviewVersion.reviewedSharedHall!.previousReportVersion=2;assert(!badReviewVersion.valid)
        let bound=try pair.reviewingSharedHall(sourceBusID:busID,sends:sends,acknowledgedApproximation:true)
        assert(bound.document.version==3 && bound.document.valid)
        assert(bound.document.sources==pair.document.sources && bound.document.definitions==pair.document.definitions,"Original source scope, parameters and definitions must remain unchanged")
        assert(bound.preparedLayers[source.id]!.audioRouting.sharedHallSend==0.2 && bound.preparedLayers[second.id]!.audioRouting.sharedHallSend==0.4)
        assert(bound.preparedLayers[source.id]!.gain==layer.gain && bound.preparedLayers[second.id]!.gain==0.35)
        let restored=try bound.removingSharedHallReview()
        assert(restored.document==pair.document && restored.preparedLayers==pair.preparedLayers,"Removing review restores exact prior routes, including nil")
        refused {_ = try bound.reviewingSharedHall(sourceBusID:busID,sends:sends,acknowledgedApproximation:true)}
        var changedRoute=bound
        changedRoute.preparedLayers[source.id]!.channelSettings.audioRouting!.sharedHallSend=0.8
        refused {_ = try changedRoute.removingSharedHallReview()}
        refused {_ = try changedRoute.assemble()}
        var unrelated=pair
        unrelated.preparedLayers[second.id]!.channelSettings.audioRouting=StripAudioRouting(mainOutput:true,sharedHallSend:0.5)
        refused {_ = try unrelated.reviewingSharedHall(sourceBusID:busID,sends:[source.id:0.2],acknowledgedApproximation:true)}
        var invalidBinding=bound.document
        invalidBinding.reviewedSharedHall!.sends.append(invalidBinding.reviewedSharedHall!.sends[0]);assert(!invalidBinding.valid)
        invalidBinding=bound.document;invalidBinding.version=2;assert(!invalidBinding.valid)
        invalidBinding=bound.document;invalidBinding.reviewedSharedHall!.destination="unknown";assert(!invalidBinding.valid)
        invalidBinding=bound.document;invalidBinding.reviewedSharedHall!.sourceBusID=source.id;assert(!invalidBinding.valid)
        invalidBinding=bound.document;invalidBinding.reviewedSharedHall!.acknowledgedApproximation=false;assert(!invalidBinding.valid)
        let boundPatch=try bound.assemble(including:[source.id])
        assert(boundPatch.layers.filter(\.loaded).count==1 && boundPatch.layers.count==15,"A bus never consumes a sound position; omitted inputs stay omitted")
        assert(boundPatch.deconstruction!.sources.first{$0.id==second.id}!.destinationLayerID==nil)
        assert(boundPatch.deconstruction!.reviewedSharedHall!.sends.count==2,"Retain explicit review provenance even for an omitted input")
        let omittedReviews=boundPatch.deconstruction!.sharedHallInputReviews(in:boundPatch.layers)
        assert(omittedReviews.first{$0.id==source.id}!.assignment == .configured)
        assert(omittedReviews.first{$0.id==second.id}!.assignment == .omitted)
        let allBound=try bound.assemble()
        let originalReport=allBound.deconstruction!
        var moved=allBound;moved.layers.swapAt(0,4)
        let movedReview=moved.deconstruction!.sharedHallInputReviews(in:moved.layers).first{$0.id==source.id}!
        assert(movedReview.stripIndex==4 && movedReview.assignment == .configured,"Saved mapping follows layer identity after reordering")
        moved.layers[4].name="Renamed after import";moved.layers[4].gain=0.1
        let renamed=moved.deconstruction!.sharedHallInputReviews(in:moved.layers).first{$0.id==source.id}!
        assert(renamed.stripName=="Renamed after import" && renamed.sourceName==source.name && renamed.assignment == .configured,"Current labels and original source labels remain distinct")
        moved.layers[4].channelSettings.audioRouting!.sharedHallSend=0.8
        let editedReview=moved.deconstruction!.sharedHallInputReviews(in:moved.layers).first{$0.id==source.id}!
        assert(editedReview.assignment == .changed && editedReview.reviewedSend==0.2 && editedReview.currentRoute?.sharedHallSend==0.8)
        moved=allBound;moved.layers[0].external!.name="Replacement engine"
        let replacementReview=moved.deconstruction!.sharedHallInputReviews(in:moved.layers).first{$0.id==source.id}!
        assert(replacementReview.instrumentChanged && replacementReview.assignment == .changed)
        moved=allBound;moved.layers[0].external=nil
        assert(moved.deconstruction!.sharedHallInputReviews(in:moved.layers).first{$0.id==source.id}!.assignment == .unavailable)
        moved=allBound;moved.layers[0].midiDestinationID=1
        assert(moved.deconstruction!.sharedHallInputReviews(in:moved.layers).first{$0.id==source.id}!.currentRoute==nil)
        moved=allBound;moved.layers[0]=Layer.empty()
        assert(moved.deconstruction!.sharedHallInputReviews(in:moved.layers).first{$0.id==source.id}!.assignment == .removed)
        let duplicate=allBound.duplicate()
        assert(duplicate.deconstruction!.sharedHallInputReviews(in:duplicate.layers).allSatisfy{$0.assignment == .configured},"Duplicating a patch remaps live layer identities while preserving source IDs")
        assert(moved.deconstruction==originalReport && document.sharedHallInputReviews(in:allBound.layers).isEmpty,"Comparisons never rewrite import provenance or invent legacy bindings")
        print("PASS: saved hall review follows reordered/duplicated strip IDs, distinguishes omitted/removed/internal-unavailable/edited/replaced states, and retains original provenance")
        var session=Setlist();session.patches=[boundPatch];try session.validate()
        let reopenedSession=try JSONDecoder().decode(Setlist.self,from:JSONEncoder().encode(session));try reopenedSession.validate()
        assert(reopenedSession.patches[0].deconstruction==boundPatch.deconstruction && reopenedSession.patches[0].layers==boundPatch.layers)
        print("PASS: reviewed shared hall bindings, independent native levels, source preservation, exact reversal, CAS refusal, malformed references, omitted inputs and session round trip")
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
