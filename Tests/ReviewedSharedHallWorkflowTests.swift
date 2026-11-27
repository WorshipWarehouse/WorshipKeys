import Foundation

@main struct ReviewedSharedHallWorkflowTests {
    @MainActor static func main()throws {
        let archive=UUID().uuidString
        var entries:[LibrarySound]=[],channels:[MainStagePatch.Channel]=[]
        for index in 0..<2 {
            let hash=String(repeating:index==0 ? "a":"b",count:64)
            var layer=TestFixtures.layer(index,gain:0.4);layer.name=index==0 ? "Copper Strings":"Glass Atmosphere"
            layer.external=TestFixtures.padSound();layer.external!.name=layer.name
            let file="instrument-\(index).cst"
            channels.append(.init(name:layer.name,file:file,sha256:hash,instruments:["fixture.exs"],devices:[.init(name:"EXS24",offset:0,byteCount:64,format:"EFMS")],hasMappings:false,hasMIDIState:false,parameterSummary:[:]))
            entries.append(.init(id:"mainstage-channel-"+hash+"-generated",name:layer.name,collection:"Generated",sound:layer.external,layer:layer,sourceArchiveID:archive))
        }
        var bus=channels[0];bus.name="Original shared space";bus.file="bus.cst";bus.isBus=true
        bus.devices=[.init(name:"Untranslated Reverb",offset:0,byteCount:64,format:"PSDD")]
        let report=MainStagePatch.Report(sourceArchiveID:archive,name:"Shared bus fixture",channels:channels+[bus],blockers:[],preservedFiles:["data.plist":String(repeating:"c",count:64)])
        let plan=try MainStagePatch.deconstruction(report,entries:entries)
        let ids=plan.document.sources.filter{$0.role == .instrument}.map(\.id)
        assert(ids.count==2 && ids.allSatisfy{plan.preparedLayers[$0] != nil})
        let bound=try plan.reviewingSharedHall(sourceBusID:plan.document.reviewableSharedBuses[0].id,sends:[ids[0]:0.7,ids[1]:0.3],acknowledgedApproximation:true)
        let patch=try bound.assemble()
        let store=PerformanceStore();store.setlist=Setlist();store.setlist.patches=[patch]
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        defer{store.stopAudio()}
        assert(store.started)
        let rack=store.audio.externalRack!
        assert(rack.debugSharedHallDestination(channel:0)==rack.debugSharedHallDestination(channel:1) && rack.debugSharedHallNodeCount==3)
        func energy(_ blocks:Int)throws->Double {
            var sum=0.0
            for _ in 0..<blocks {
                let out=try store.audio.offlineBlock()
                for c in 0..<2 {for i in 0..<Int(out.frameLength) {let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);sum+=x*x}}
            }
            return sum
        }
        func pulse(_ channel:Int)throws->(Double,Double) {
            store.panic();_ = try energy(32)
            rack.noteOn(channel:channel,key:60,pitch:60,velocity:0.7,sourceID:100)
            let onset=try energy(24);rack.panic(channel);_ = try energy(4)
            return (onset,try energy(32))
        }
        for index in 0..<2 {
            let rendered=try pulse(index)
            assert(rendered.0>0.001 && rendered.1>0.00001,"Each reviewed input must play and feed the one shared hall: \(index), \(rendered)")
            assert(store.patch.layers[index].external==plan.preparedLayers[ids[index]]!.external)
        }
        let untouched=store.patch.layers[1]
        var edit=store.patch.layers[0];edit.channelSettings.audioRouting!.sharedHallSend=0
        store.commitLayer(0,edit)
        assert(store.patch.layers[1]==untouched,"Editing one imported route cannot change another input")
        store.save()
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let saved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")))
        try saved.validate()
        assert(saved.patches[0].deconstruction==patch.deconstruction && saved.patches[0].layers==store.patch.layers)
        assert(saved.patches[0].deconstruction!.sources.last!.components!.allSatisfy{$0.scope == .sharedBus && $0.destination == .sourceArchive})
        print("PASS: two deconstructed sampled inputs render through one reviewed native hall, with original source scope, independent route edits and persisted provenance")
    }
}
