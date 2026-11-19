import Foundation
import CoreMIDI
import Darwin
@main struct MIDIInputTests {
 static func main() throws {
    let input = MIDIInput()
    var events: [(Int32,UInt8,UInt8,UInt8,Double,Bool)] = [], removed: [Int32] = [], changes = 0
    var tracked=Set<Int32>()
    input.onSourceEvent = { if tracked.contains($0) {events.append(($0,$1,$2,$3,$4,$5))} }
    input.onDisconnect = { if tracked.contains($0) {removed.append($0)} }
    input.onDevices = { _,error in assert(error == nil,error ?? ""); changes += 1 }
    input.start(); input.start() // idempotent
    var client = MIDIClientRef(), a = MIDIEndpointRef(), b = MIDIEndpointRef()
    assert(MIDIClientCreateWithBlock("StageKeys Keyboard Test" as CFString,&client,nil)==noErr)
    defer { if a != 0 { MIDIEndpointDispose(a) }; if b != 0 { MIDIEndpointDispose(b) }; input.stop(); MIDIClientDispose(client) }
    let token=UUID().uuidString
    assert(MIDISourceCreate(client,"Keyboard A \(token)" as CFString,&a)==noErr)
    assert(MIDISourceCreate(client,"Keyboard B \(token)" as CFString,&b)==noErr)
    var waitPhase=0
    func wait(_ condition: ()->Bool) { waitPhase+=1;let end=Date().addingTimeInterval(10); while !condition() && Date()<end { RunLoop.current.run(until:Date().addingTimeInterval(0.01)) }; assert(condition(),"MIDI wait phase \(waitPhase), events \(events.count), sources \(input.sources.count), disconnects \(removed.count)") }
    wait { input.sources.contains(where:{$0.endpoint==a && $0.connected}) && input.sources.contains(where:{$0.endpoint==b && $0.connected}) }
    assert(!input.sources.contains(where:{$0.name == "StageKeys to External App"}))
    let idA=input.sources.first(where:{$0.endpoint==a})!.id, idB=input.sources.first(where:{$0.endpoint==b})!.id
    tracked=[idA,idB]
    let before=changes
    for _ in 0..<20 { input.refresh() }
    assert(changes==before && removed.isEmpty,"Refresh must preserve stable connections")
    func send(_ source:MIDIEndpointRef,_ status:UInt8,_ note:UInt8,_ velocity:UInt8) {
        var list=MIDIPacketList()
        withUnsafeMutablePointer(to:&list) { p in
            let packet=MIDIPacketListInit(p); let bytes:[UInt8]=status>=0xf8 ? [status]:[status,note,velocity]
            bytes.withUnsafeBufferPointer { v in assert(MIDIPacketListAdd(p,MemoryLayout<MIDIPacketList>.size,packet,0,bytes.count,v.baseAddress!) != nil) }
            assert(MIDIReceived(source,p)==noErr)
        }
    }
    send(a,0x90,60,100); send(b,0x92,60,80)
    wait { events.count==2 }
    assert(events[0].0==idA && events[0].1==0x90 && events[0].2==60 && events[0].3==100)
    assert(events[1].0==idB && events[1].1==0x92)
    send(a,0xb0,64,127); send(a,0x80,60,0); send(b,0x82,60,0)
    wait { events.count==5 }
    MIDIEndpointDispose(a); a=0
    wait { removed.contains(idA) }
    assert(!removed.contains(idB))
    assert(input.sources.contains(where:{$0.id==idB && $0.connected}))
    send(b,0x92,67,127); wait { events.count==6 }
    // Distinct clock packets in one list must retain distinct driver times.
    var timebase=mach_timebase_info_data_t();mach_timebase_info(&timebase)
    let ticksPerSecond=Double(timebase.denom)*1_000_000_000/Double(timebase.numer)
    let first=mach_absolute_time()-UInt64(ticksPerSecond*0.1),second=first+UInt64(ticksPerSecond*0.02)
    var clocks=MIDIEventList()
    withUnsafeMutablePointer(to:&clocks) { list in
        var packet=MIDIEventListInit(list,._1_0),word:UInt32=0x10F80000
        packet=MIDIEventListAdd(list,MemoryLayout<MIDIEventList>.size,packet,first,1,&word)
        _ = MIDIEventListAdd(list,MemoryLayout<MIDIEventList>.size,packet,second,1,&word)
        assert(list.pointee.numPackets==2)
        assert(MIDIReceivedEventList(b,list)==noErr)
    }
    wait { events.count==8 }
    assert(events[6].1==0xf8 && events[7].1==0xf8)
    let expected=Double(second-first)/ticksPerSecond
    assert(abs((events[7].4-events[6].4)-expected)<0.00001,"Each packet needs its own stamp, not the first stamp in the list")
    assert(events[6].5 && events[7].5)
    // A source can change unique ID without changing its endpoint handle.
    // Treat that as ownership replacement, not a stable existing connection.
    let staleIdentity = input.debugDeferredDelivery(endpoint:b,status:0x92,a:72,b:100)!
    let replacementID = idB ^ 0x20000000
    assert(replacementID != 0 && replacementID != idA)
    assert(MIDIObjectSetIntegerProperty(b,kMIDIPropertyUniqueID,replacementID)==noErr)
    tracked.insert(replacementID)
    input.refresh()
    assert(removed.filter { $0 == idB }.count == 1,
           "Replacing a source identity must release the old owner's notes")
    assert(input.sources.contains { $0.endpoint == b && $0.id == replacementID && $0.connected })
    staleIdentity()
    assert(events.count == 8, "A queued packet must not cross an identity replacement")
    send(b,0x92,69,100)
    wait { events.count == 9 }
    assert(events.last!.0 == replacementID,
           "New input must belong to the replacement identity, not the prior owner")
    // A live source reconnects to the same endpoint after stop/start, but an
    // event captured from the old connection must never be delivered there.
    for _ in 0..<5 {
        let staleRestart = input.debugDeferredDelivery(endpoint:b,status:0x92,a:73,b:100)!
        let count = events.count
        input.stop(); input.start()
        assert(input.sources.contains { $0.endpoint == b && $0.id == replacementID && $0.connected })
        staleRestart()
        assert(events.count == count, "Stop/start must revoke queued packets")
        assert(input.debugConnectionCount == input.sources.filter(\.connected).count)
        send(b,0x92,74,100)
        wait { events.count == count + 1 }
        assert(events.last!.0 == replacementID)
    }
    let staleIgnored = input.debugDeferredDelivery(endpoint:b,status:0x92,a:75,b:100)!
    let count = events.count
    input.ignoreSources([replacementID]); input.ignoreSources([])
    staleIgnored()
    assert(events.count == count, "Ignoring and reopening a source revokes its queued events")
    send(b,0x92,76,100)
    wait { events.count == count + 1 }
    print("PASS: MIDI plug-and-play after launch, two sources/channels, stable refresh, sustain, note-off, unplug, replaced identities, stale-packet rejection and surviving input")
 }
}
