import Foundation

@main struct ReorderedMIDIControlsTests {
    @MainActor static func main()throws {
        let store=PerformanceStore();store.setlist=TestFixtures.setlist()
        for index in 0..<2 {
            var effect=AudioEffect.factoryDefault(kind:9);effect.parameters=[Float(-3-index*6)]
            store.setlist.patches[0].layers[index].effects[0]=effect
        }
        let original=store.patch.layers[0].id,other=store.patch.layers[1].id
        store.setlist.assignments=[28:0,29:1]
        store.setlist.controlAssignments=[20:.soundLevel(0),21:.effectEnabled(0,0,9),22:.effectParameter(0,0,9,0),23:.master,24:.snapshot(2),25:.tonicLevel,26:.soundLevel(1),27:.effectParameter(1,0,9,0)]
        try store.setlist.validate()
        store.learningTarget = .effectParameter(0,0,9,0);store.learning=1
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        defer{store.stopAudio()}
        store.moveLayer(0,2)
        assert(store.patch.layers[2].id==original && store.patch.layers[1].id==other)
        assert(store.setlist.controlAssignments?[21] == .effectEnabled(2,0,9),"Swap must move learned bypass with its sound")
        assert(store.setlist.controlAssignments?[22] == .effectParameter(2,0,9,0),"Swap must move learned parameters with their sound")
        assert(store.setlist.controlAssignments?[20] == .soundLevel(2) && store.setlist.assignments[28]==2)
        assert(store.learningTarget == .effectParameter(2,0,9,0) && store.learning==1,"Pending learn must follow its original sound")
        store.learningTarget=nil;store.learning=nil
        func cc(_ number:UInt8,_ value:UInt8) {store.midi.onSourceEvent?(123,0xb0,number,value,ProcessInfo.processInfo.systemUptime,false)}
        let untouched=store.patch.layers[1]
        cc(22,127)
        assert(store.patch.layers[2].effects[0].values[0]==store.patch.layers[2].effects[0].macroDescriptor(0)!.maximum)
        assert(store.patch.layers[1]==untouched,"Same-kind effect on another sound must not receive the moved controller")
        cc(21,0);assert(!store.patch.layers[2].effects[0].enabled && store.patch.layers[1].effects[0].enabled)
        cc(21,127);cc(20,64);assert(abs(store.patch.layers[2].gain-Float(64)/127)<0.00001)
        store.learningTarget = .effectEnabled(2,0,9);store.learning=1
        store.reorderLayer(2,0)
        assert(store.patch.layers[0].id==original && store.patch.layers[2].id==other)
        assert(store.setlist.controlAssignments?[21] == .effectEnabled(0,0,9) && store.setlist.controlAssignments?[22] == .effectParameter(0,0,9,0))
        assert(store.setlist.controlAssignments?[27] == .effectParameter(2,0,9,0) && store.setlist.assignments[29]==2)
        assert(store.learningTarget == .effectEnabled(0,0,9) && store.learning==2)
        store.learningTarget=nil;store.learning=nil
        assert(store.setlist.controlAssignments?[23] == .master && store.setlist.controlAssignments?[24] == .snapshot(2) && store.setlist.controlAssignments?[25] == .tonicLevel)
        let after=store.patch.layers[2];cc(22,0)
        assert(store.patch.layers[0].effects[0].values[0]==store.patch.layers[0].effects[0].macroDescriptor(0)!.minimum && store.patch.layers[2]==after)
        cc(22,120) // Restore an audible gain after proving the minimum parameter value.
        store.audio.noteOn(key:60,pitch:60,instrument:-1,layer:0,velocity:0.8)
        var energy=0.0
        for _ in 0..<12 {let out=try store.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(out.frameLength) {let x=Double(out.floatChannelData![c][i]);assert(x.isFinite);energy+=x*x}}}
        assert(energy>0.000001,"Reordered source must still produce native audio after learned parameter edits")
        store.panic()
        store.moveLayer(0,2)
        assert(store.patch.layers[2].id==original && store.patch.layers[0].id==other)
        assert(store.setlist.controlAssignments?[22] == .effectParameter(2,0,9,0) && store.setlist.controlAssignments?[27] == .effectParameter(0,0,9,0),"Swapping two populated sounds must remap both sets of effect controls")
        let movedOriginal=store.patch.layers[2];cc(27,127)
        assert(store.patch.layers[0].effects[0].values[0]==store.patch.layers[0].effects[0].macroDescriptor(0)!.maximum && store.patch.layers[2]==movedOriginal)
        store.save()
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let saved=try JSONDecoder().decode(Setlist.self,from:Data(contentsOf:root.appendingPathComponent("setlist.json")));try saved.validate()
        assert(saved.controlAssignments==store.setlist.controlAssignments && saved.assignments==store.setlist.assignments && saved.patches[0].layers==store.patch.layers)
        print("PASS: swap/drag reorder remap sound, effect bypass/parameter and pending learn targets; global targets stay fixed; real Store MIDI dispatch edits only the moved source, native audio and persistence survive")
    }
}
