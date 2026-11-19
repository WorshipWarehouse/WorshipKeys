import Foundation
import CoreMIDI
@main struct ExternalMIDITests {
    static func main() throws {
        try sharedDestinationOwnership()
        let output = try ExternalMIDIOutput()
        var source: MIDIEndpointRef = 0
        for i in 0..<MIDIGetNumberOfSources() {
            let candidate = MIDIGetSource(i)
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(candidate, kMIDIPropertyName, &name)
            if name?.takeRetainedValue() as String? == "StageKeys to External App" { source = candidate }
        }
        assert(source != 0)
        var client = MIDIClientRef(), port = MIDIPortRef()
        let lock = NSLock()
        var events: [[UInt8]] = []
        assert(MIDIClientCreateWithBlock("StageKeys Test Listener" as CFString, &client, nil) == noErr)
        assert(MIDIInputPortCreateWithBlock(client, "Listener" as CFString, &port) { list, _ in
            var packet=UnsafeRawPointer(list).advanced(by:MemoryLayout<MIDIPacketList>.offset(of:\.packet)!).assumingMemoryBound(to:MIDIPacket.self)
            lock.lock();defer{lock.unlock()}
            for _ in 0..<list.pointee.numPackets {
                let bytes=UnsafeRawPointer(packet).advanced(by:MemoryLayout<MIDIPacket>.offset(of:\.data)!).assumingMemoryBound(to:UInt8.self)
                // CoreMIDI may coalesce several three-byte note messages into
                // one packet; assert message delivery, not packet boundaries.
                for offset in stride(from:0,to:Int(packet.pointee.length),by:3) where offset+2<Int(packet.pointee.length) {
                    events.append(Array(UnsafeBufferPointer(start:bytes+offset,count:3)))
                }
                packet=UnsafePointer(MIDIPacketNext(packet))
            }
        } == noErr)
        defer { MIDIPortDispose(port); MIDIClientDispose(client) }
        assert(MIDIPortConnectSource(port, source, nil) == noErr)
        // The hosted port is listed first and stays virtual through a refresh.
        assert(output.destinations.first?.id == ExternalMIDIOutput.broadcastID)
        assert(output.destinations.first?.virtual == true)
        assert(output.refresh().contains { $0.id == ExternalMIDIOutput.broadcastID })
        try output.send(destinationID: ExternalMIDIOutput.broadcastID, status: 0x92, data1: 60, data2: 100)
        try output.send(destinationID: ExternalMIDIOutput.broadcastID, status: 0x82, data1: 60, data2: 0)
        // Channel mapping is carried in the status byte, not rewritten.
        try output.send(destinationID: ExternalMIDIOutput.broadcastID, status: 0x93, data1: 62, data2: 90)
        // An unknown destination reports a disconnected output instead of dropping it.
        do {
            try output.send(destinationID: 123_456_789, status: 0x90, data1: 60, data2: 100)
            assertionFailure("An unknown MIDI destination was accepted")
        } catch {}
        do {
            var own = ExternalMIDIDestination(id: 7, name: "Self", endpoint: 7)
            own.virtual = true
            assert(ExternalMIDIRouting.isLoop(own, ownSourceID: 7))
            assert(ExternalMIDIRouting.resolve(7, in: [own], ownSourceID: 7) == nil)
        }
        let end = Date().addingTimeInterval(2)
        while Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            lock.lock(); let count = events.count; lock.unlock()
            if count >= 3 { break }
        }
        lock.lock(); let result = events; lock.unlock()
        assert(result == [[0x92,60,100],[0x82,60,0],[0x93,62,90]], "Virtual MIDI delivery failed: \(result)")
        print("PASS: external-app virtual source delivers channel-specific note-on, note-off and channel-mapped data")
    }
    /// Two layers and independent input owners can share a destination/channel.
    /// Assert actual CoreMIDI bytes, including an ordering marker before checking
    /// the absence of an early note-off.
    static func sharedDestinationOwnership() throws {
        let store=PerformanceStore()
        defer { store.stopAudio(); store.midi.stop() }
        var client=MIDIClientRef(), destination=MIDIEndpointRef()
        let lock=NSLock()
        var events:[[UInt8]]=[]
        assert(MIDIClientCreateWithBlock("Generated shared MIDI gate" as CFString,&client,nil)==noErr)
        assert(MIDIDestinationCreateWithBlock(client,"Generated shared gate \(UUID().uuidString)" as CFString,&destination) { list,_ in
            var packet=UnsafeRawPointer(list).advanced(by:MemoryLayout<MIDIPacketList>.offset(of:\.packet)!).assumingMemoryBound(to:MIDIPacket.self)
            lock.lock(); defer {lock.unlock()}
            for _ in 0..<list.pointee.numPackets {
                let bytes=UnsafeRawPointer(packet).advanced(by:MemoryLayout<MIDIPacket>.offset(of:\.data)!).assumingMemoryBound(to:UInt8.self)
                for offset in stride(from:0,to:Int(packet.pointee.length),by:3) where offset+2<Int(packet.pointee.length) {
                    events.append(Array(UnsafeBufferPointer(start:bytes+offset,count:3)))
                }
                packet=UnsafePointer(MIDIPacketNext(packet))
            }
        } == noErr)
        defer { MIDIEndpointDispose(destination); MIDIClientDispose(client) }
        var identity:Int32=0
        assert(MIDIObjectGetIntegerProperty(destination,kMIDIPropertyUniqueID,&identity)==noErr)
        store.refreshMIDIDestinations()
        var layers=(0..<15).map { _ in Layer.empty() }
        for index in 0..<2 { layers[index].midiDestinationID=identity; layers[index].midiOutputChannel=3 }
        store.setlist.patches=[Patch(name:"Generated shared gates",layers:layers,snapshots:[])]
        try store.audio.prepareOffline(); store.start()
        func snapshot()->[[UInt8]] { lock.lock(); defer {lock.unlock()}; return events }
        func wait(_ reason:String,_ predicate:()->Bool) {
            let deadline=Date().addingTimeInterval(5)
            while !predicate() && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.005))}
            assert(predicate(),reason)
        }
        store.noteOn(60,velocity:1)
        wait("The first shared gate must reach the destination") { snapshot().contains([0x93,60,127]) }
        store.midiFX.noteOn(channel:0,key:1024,pitch:60,velocity:0.5,sourceID:101)
        store.noteOff(60)
        // The marker travels through the same production output port. Waiting
        // for both layer CCs observes all preceding messages without a sleep.
        store.modWheel=0.5
        wait("Output ordering marker must arrive") { snapshot().filter { $0 == [0xb3,1,64] }.count==2 }
        let notes=snapshot().filter { $0[0] & 0xf0 == 0x90 || $0[0] & 0xf0 == 0x80 }
        assert(notes == [[0x93,60,127]],
               "A shared pitch sends one gate and no release while another owner remains: \(notes)")
        store.midiFX.noteOff(channel:0,key:1024)
        wait("The last owner must release the destination gate") { snapshot().contains([0x83,60,0]) }
        let final=snapshot().filter { $0[0] & 0xf0 == 0x90 || $0[0] & 0xf0 == 0x80 }
        assert(final == [[0x93,60,127],[0x83,60,0]])
    }

}
