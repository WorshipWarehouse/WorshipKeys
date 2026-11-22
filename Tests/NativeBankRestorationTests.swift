import Foundation

/// Exercises existing bank-backed sampler hosting, not a new bank-import workflow.
@main struct NativeBankRestorationTests {
    @MainActor static func main() throws {
        let store=PerformanceStore(),rack=store.audio.externalRack!
        let data=TestFixtures.soundFont(),file=rack.libraryURL.appendingPathComponent("Generated-lifecycle.sf2")
        try data.write(to:file)
        var lower=Layer(name:"Lower program",instrument:-1,gain:0.4)
        lower.external=ExternalSound(kind:.soundBank,name:"Generated zero",fileName:file.lastPathComponent,program:0,bankMSB:121,bankLSB:0)
        lower.low=0;lower.high=59;lower.pan = -1
        var upper=Layer(name:"Upper program",instrument:-1,gain:0.4)
        upper.external=ExternalSound(kind:.soundBank,name:"Generated one",fileName:file.lastPathComponent,program:1,bankMSB:121,bankLSB:0)
        upper.low=60;upper.high=127;upper.pan=1
        var layers=(0..<15).map{_ in Layer.empty()};layers[0]=lower;layers[1]=upper
        store.setlist.patches.append(Patch(name:"Generated bank lifecycle",layers:layers,snapshots:[]));store.choose(store.setlist.patches.count-1)
        try store.audio.prepareOffline();store.master=0.1;store.reverb=0;store.start()
        func energy(_ note:Int)throws->(Double,Double,Int) {
            store.panic();store.noteOn(note,velocity:0.45)
            for _ in 0..<4 {_ = try store.audio.offlineBlock()}
            var e=[0.0,0.0],previous=0.0,crossings=0
            for _ in 0..<24 {
                let buffer=try store.audio.offlineBlock()
                for frame in 0..<Int(buffer.frameLength) {
                    var mono=0.0
                    for channel in 0..<2 {let sample=Double(buffer.floatChannelData![channel][frame]);assert(sample.isFinite);e[channel]+=sample*sample;mono+=sample}
                    if previous<=0 && mono>0 {crossings+=1};previous=mono
                }
            }
            store.noteOff(note);return (e[0],e[1],crossings)
        }
        func isolated(_ a:(Double,Double,Int),_ b:(Double,Double,Int)) {
            assert(a.0>0.001 && a.1<a.0*0.0001 && b.1>0.001 && b.0<b.1*0.0001,"Original bank identities and stereo split must survive: \(a), \(b)")
        }
        let a=try energy(59),b=try energy(60);isolated(a,b)
        assert(Double(b.2)>Double(a.2)*1.8 && Double(b.2)<Double(a.2)*2.4,"Distinct programs retain distinct generated sample pitches")
        let before=rack.samplerRestorationCount
        try store.audio.withGraphChanges {store.audio.configure(2,lower)}
        assert(rack.samplerRestorationCount>before)
        try rack.remove(2)
        enum Expected:Error {case rollback}
        do {try store.audio.withGraphChanges {try rack.remove(1);throw Expected.rollback}}catch Expected.rollback {}
        assert(rack.unit(channel:0) != nil && rack.unit(channel:1) != nil)
        let restoredA=try energy(59),restoredB=try energy(60);isolated(restoredA,restoredB)
        assert(abs(restoredA.2-a.2)<=2 && abs(restoredB.2-b.2)<=2,"Rollback retains each program's rendered pitch")
        let after=try Data(contentsOf:file);assert(after==data,"Restoration must not rewrite original bank bytes")
        store.panic();store.stopAudio()
        print("PASS native bank lifecycle: original program recipes, real split/pitch/stereo rendering, graph addition/removal, rollback, unchanged bytes and clean teardown")
    }
}
