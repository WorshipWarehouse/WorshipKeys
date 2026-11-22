import Foundation

@main struct StripSoloTests {
    static func main() throws {
        let store=PerformanceStore();try store.audio.prepareOffline();store.start();defer{store.audio.stop()}
        store.master=0.2;store.reverb=0
        for index in 0..<15 {store.removeSound(index)}
        var left=TestFixtures.layer(0,gain:0.3,name:"Left source");left.pan = -1
        var right=TestFixtures.layer(1,gain:0.3,name:"Right source");right.pan=1
        store.commitLayer(0,left);store.commitLayer(1,right)
        func energy() throws -> (Double,Double) {
            // Allow the existing 25 ms fader ramp and native mixer pipeline four
            // 512-frame quanta (42.7 ms). Validate every transition sample, then
            // apply the unchanged strict steady-state silence bound. This is
            // control settling in an offline render, not hardware latency.
            for _ in 0..<4 {
                let transition=try store.audio.offlineBlock()
                for channel in 0..<2 {for frame in 0..<Int(transition.frameLength) {
                    let value=transition.floatChannelData![channel][frame];assert(value.isFinite && abs(value)<1)
                }}
            }
            var totals=[0.0,0.0]
            for _ in 0..<24 {
                let buffer=try store.audio.offlineBlock()
                for channel in 0..<2 {for frame in 0..<Int(buffer.frameLength) {
                    let value=Double(buffer.floatChannelData![channel][frame]);assert(value.isFinite);totals[channel]+=value*value
                }}
            }
            return (totals[0],totals[1])
        }
        func strike() {store.panic();store.noteOn(60,velocity:0.8)}
        strike();let both=try energy();assert(both.0>0.001 && both.1>0.001)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let authored=try encoder.encode(store.setlist)
        store.toggleSolo(0);assert(store.isSoloed(0) && !store.isSoloed(1))
        let afterSolo=try encoder.encode(store.setlist)
        assert(afterSolo==authored,"Solo must not rewrite authored gains or mute state")
        store.setGain(1,0.9);strike();let isolated=try energy()
        assert(isolated.0>0.001 && isolated.1<isolated.0*0.0001,"Later fader writes must not defeat solo: left=\(isolated.0), right=\(isolated.1), baseline=\(both)")
        store.mute(0);strike();let muted=try energy();assert(muted.0+muted.1<0.000001,"Mute overrides solo")
        store.mute(0);store.toggleSolo(1);strike();let multi=try energy();assert(multi.0>0.001 && multi.1>0.001)
        store.toggleSolo(1)
        var snapshot=Snapshot(name:"Solo-safe scene",gains:Array(repeating:0.4,count:15));snapshot.emptySlot=false;snapshot.seconds=0
        store.recall(snapshot);strike();let scene=try energy();assert(scene.0>0.001 && scene.1<scene.0*0.0001,"Snapshot gain writes must retain solo")
        var preview=TestFixtures.layer(2,gain:0.3,name:"Audition source");preview.pan=1
        guard let previewToken=store.auditionLibrarySound(1,preview) else{fatalError(store.message ?? "Audition was refused")}
        store.audio.noteOn(key:9999,pitch:67,instrument:-1,layer:1,velocity:0.8)
        let previewOutput=try energy();assert(previewOutput.1>0.001,"Isolated library audition must not be blocked by performance solo")
        store.endAudition(previewToken);assert(store.isSoloed(0))
        strike();let restoredSolo=try energy();assert(restoredSolo.0>0.001 && restoredSolo.1<restoredSolo.0*0.0001,"Ending audition must restore the performance solo gate")
        let selectedID=store.patch.layers[0].id
        store.reorderLayer(0,2);assert(store.patch.layers[2].id==selectedID && store.isSoloed(2) && !store.isSoloed(0))
        store.removeSound(2);assert(store.soloedLayerIDs.isEmpty,"Removing the last soloed source restores the remaining mix")
        // Channel 15 is the independent tonic pool and is not gated by strip solo.
        assert(store.audio.configure(15,TestFixtures.layer(2,gain:0.2)))
        store.audio.gain(15,0.2,seconds:0);store.audio.setSoloChannels([0])
        store.audio.noteOn(key:100000,pitch:48,instrument:-1,layer:15,velocity:0.8)
        let tonic=try energy();assert(tonic.0+tonic.1>0.001,"Tonic must remain independent of the 15-strip solo gate")
        store.audio.panic(channel:15);store.audio.setSoloChannels([])
        // Observe the real Store dispatch boundary without sending to user devices.
        var sent:[(Int32,UInt8,UInt8,UInt8)]=[]
        store.debugSendMIDI={sent.append(($0,$1,$2,$3))}
        var first=Layer(name:"External one",instrument:-1,gain:0.6);first.midiDestinationID=123;first.midiOutputChannel=0
        var second=Layer(name:"External two",instrument:-1,gain:0.4);second.midiDestinationID=123;second.midiOutputChannel=0
        store.commitLayer(3,first);store.commitLayer(4,second)
        store.toggleSolo(3);assert(store.soloedLayerIDs.isEmpty && store.message?.contains("sharing") == true,"An inseparable external route must be refused")
        second.midiOutputChannel=1;store.commitLayer(4,second)
        store.toggleSolo(3);assert(store.isSoloed(3))
        sent=[];store.setGain(4,0.9)
        assert(sent.contains{$0.1==0xb1 && $0.2==7 && $0.3==0},"Excluded MIDI fader updates must remain silent")
        sent=[];store.noteOn(64,velocity:0.8)
        assert(sent.contains{$0.1==0x90 && $0.2==64} && !sent.contains{$0.1==0x91},"Only the selected external source receives Note On")
        store.noteOff(64)
        second.midiOutputChannel=0;store.commitLayer(4,second)
        assert(store.soloedLayerIDs.isEmpty && store.message?.contains("Solo cleared") == true,"A routing edit must not leave a falsely isolated shared channel")
        second.midiOutputChannel=1;store.commitLayer(4,second);store.toggleSolo(3)
        store.addPatch("Another patch");assert(store.soloedLayerIDs.isEmpty,"Patch changes clear transient solo")
        let restarted=PerformanceStore();assert(restarted.soloedLayerIDs.isEmpty,"Solo is not an authored/persisted mute")
        print("PASS: real-engine stereo solo, independent gain/mute, snapshots, identity/reorder/removal, tonic, isolated MIDI dispatch and shared-route refusal")
    }
}
