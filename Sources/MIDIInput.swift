import Foundation
import CoreMIDI
import Darwin

struct MIDIInputSource: Identifiable, Equatable {
    var id: Int32
    var endpoint: MIDIEndpointRef
    var name: String
    var connected: Bool
}
struct MIDIKnownDevice: Identifiable, Equatable {
    var id: Int32
    var name: String
    var online: Bool
}
private final class MIDIReadContext {
    weak var input: MIDIInput?
    let connection: UInt
    init(_ input: MIDIInput, _ connection: UInt) {
        self.input = input; self.connection = connection
    }
}
private let receiveInput: @convention(c) (UnsafeMutableRawPointer?, UInt8, UInt8, UInt8, UInt64) -> Void = { context, status, a, b, packetTicks in
    guard let context else { return }
    let receiver = Unmanaged<MIDIReadContext>.fromOpaque(context).takeUnretainedValue()
    let connection = receiver.connection
    DispatchQueue.main.async { [weak input = receiver.input] in input?.deliver(connection: connection, status: status, a: a, b: b, packetTicks: packetTicks) }
}
/// CoreMIDI owns the receive thread. Device state and every public callback belong
/// to main. Connections are diffed, so an unrelated notification cannot drop notes.
final class MIDIInput {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private struct Connection {
        let identity: Int32
        let token: UInt
    }
    private var connected: [MIDIEndpointRef: Connection] = [:]
    /// Only live tokens resolve to owners. The CoreMIDI refCon is an opaque
    /// integer, never a dereferenced object with a disconnect-time lifetime.
    private var connectionOwners: [UInt: Int32] = [:]
    private var nextConnectionToken: UInt = 1
    private var poll: Timer?
    private var refreshWork: DispatchWorkItem?
    private var lastError: String?
    /// Endpoints that belong to this app (its virtual output) are never opened as
    /// inputs, so a loopback or a renamed port cannot feed output back in.
    private var ignoredSourceIDs: Set<Int32> = []
    private(set) var sources: [MIDIInputSource] = []
    private(set) var devices: [MIDIKnownDevice] = []
    var onEvent: ((UInt8, UInt8, UInt8) -> Void)?
    /// The last value is the event's timestamp: the driver's packet stamp for clock
    /// pulses when CoreMIDI supplied one, otherwise the main-queue receipt time.
    /// The last two values are the event's timestamp and whether that timestamp came
    /// from the driver's packet stamp rather than the receipt time.
    var onSourceEvent: ((Int32, UInt8, UInt8, UInt8, Double, Bool) -> Void)?
    var onDevices: ((Int, String?) -> Void)?
    var onInventory: (([MIDIInputSource], [MIDIKnownDevice]) -> Void)?
    var onDisconnect: ((Int32) -> Void)?
    private static func string(_ object: MIDIObjectRef, _ property: CFString) -> String {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(object, property, &value) == noErr else { return "" }
        return value?.takeRetainedValue() as String? ?? ""
    }
    private static func integer(_ object: MIDIObjectRef, _ property: CFString) -> Int32 {
        var value: Int32 = 0; MIDIObjectGetIntegerProperty(object, property, &value); return value
    }
    func start() {
        precondition(Thread.isMainThread)
        guard client == 0 else { refresh(); return }
        var result = MIDIClientCreateWithBlock("StageKeys Input" as CFString, &client) { [weak self] notification in
            switch notification.pointee.messageID {
            case .msgObjectAdded, .msgObjectRemoved, .msgSetupChanged, .msgPropertyChanged, .msgIOError:
                DispatchQueue.main.async { self?.scheduleRefresh() }
            default: break
            }
        }
        guard result == noErr else { report("Could not start MIDI (\(result))."); return }
        result = MIDIInputPortCreateWithProtocol(client, "StageKeys Keyboard Input" as CFString, ._1_0, &port) { [weak self] list, refCon in
            guard let self, let refCon else { return }
            let receiver = MIDIReadContext(self, UInt(bitPattern: refCon))
            withExtendedLifetime(receiver) {
                sk_read_midi_timed(list, receiveInput, Unmanaged.passUnretained(receiver).toOpaque())
            }
        }
        guard result == noErr else {
            MIDIClientDispose(client); client = 0
            report("Could not open MIDI input (\(result))."); return
        }
        refresh()
        // Some USB drivers miss a setup notification after sleep/reconnection.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common); poll = timer
    }
    /// Ignore this app's own virtual output endpoints (by unique ID, so a renamed
    /// port is still excluded) and drop any existing connection to them.
    func ignoreSources(_ ids: Set<Int32>) {
        precondition(Thread.isMainThread)
        guard ids != ignoredSourceIDs else { return }
        ignoredSourceIDs = ids
        for (endpoint,connection) in Array(connected) where ids.contains(connection.identity) {
            disconnect(endpoint)
        }
        refresh()
    }
    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.1, execute: work)
    }
    private func report(_ error: String?) {
        if error != lastError { lastError = error; onDevices?(connected.count, error) }
    }
    func refresh() {
        precondition(Thread.isMainThread)
        guard port != 0 else { return }
        var discovered: [MIDIInputSource] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let endpoint = MIDIGetSource(i)
            guard endpoint != 0, Self.integer(endpoint,kMIDIPropertyOffline) == 0 else { continue }
            let name = Self.string(endpoint,kMIDIPropertyName)
            guard name != "StageKeys to External App" else { continue }
            let display = Self.string(endpoint,kMIDIPropertyDisplayName)
            let identity = Self.integer(endpoint,kMIDIPropertyUniqueID)
            guard !ignoredSourceIDs.contains(identity) else { continue }
            discovered.append(MIDIInputSource(id: identity == 0 ? Int32(bitPattern:endpoint) : identity, endpoint: endpoint, name: display.isEmpty ? (name.isEmpty ? "MIDI Keyboard" : name) : display, connected: false))
        }
        let identities = Dictionary(uniqueKeysWithValues: discovered.map { ($0.endpoint, $0.id) })
        for endpoint in Array(connected.keys) where identities[endpoint] != connected[endpoint]?.identity {
            disconnect(endpoint)
        }
        var failure: String?
        for i in discovered.indices {
            let source = discovered[i]
            if connected[source.endpoint] == nil {
                // Never reuse a token across refresh or stop/start. A packet
                // already queued on main must not acquire a replacement owner.
                guard nextConnectionToken < UInt.max else {
                    failure = "MIDI connection identity exhausted. Restart the app."
                    continue
                }
                let token = nextConnectionToken
                nextConnectionToken += 1
                let result = MIDIPortConnectSource(port,source.endpoint,UnsafeMutableRawPointer(bitPattern:token))
                if result == noErr {
                    connected[source.endpoint] = Connection(identity: source.id, token: token)
                    connectionOwners[token] = source.id
                } else { failure = "Could not connect \(source.name) (\(result))." }
            }
            discovered[i].connected = connected[source.endpoint] != nil
        }
        var known: [MIDIKnownDevice] = []
        for i in 0..<MIDIGetNumberOfDevices() {
            let device = MIDIGetDevice(i)
            guard MIDIDeviceGetNumberOfEntities(device) > 0 else { continue }
            let display = Self.string(device,kMIDIPropertyDisplayName)
            let model = Self.string(device,kMIDIPropertyModel)
            let name = display.isEmpty ? (model.isEmpty ? Self.string(device,kMIDIPropertyName) : model) : display
            guard !name.isEmpty else { continue }
            known.append(MIDIKnownDevice(id:Self.integer(device,kMIDIPropertyUniqueID), name:name, online:Self.integer(device,kMIDIPropertyOffline)==0))
        }
        discovered.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let changed = discovered != sources || known != devices
        sources = discovered; devices = known
        if changed { onInventory?(sources, devices); onDevices?(connected.count,failure); lastError = failure }
        else { report(failure) }
    }
    /// Mach ticks per second for CoreMIDI stamps; the timebase
    /// `ProcessInfo.systemUptime` reads, so a stamp and a receipt are comparable.
    private static let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (info.numer, info.denom)
    }()
    private func disconnect(_ endpoint: MIDIEndpointRef) {
        guard let connection = connected.removeValue(forKey: endpoint) else { return }
        connectionOwners.removeValue(forKey: connection.token)
        MIDIPortDisconnectSource(port, endpoint)
        onDisconnect?(connection.identity)
    }
    #if DEBUG
    var debugConnectionCount: Int { connectionOwners.count }
    /// Capture the same token a receive callback queues, without depending on
    /// inter-thread timing in lifecycle regression tests. Delivery is production.
    func debugDeferredDelivery(endpoint: MIDIEndpointRef, status: UInt8, a: UInt8, b: UInt8) -> (() -> Void)? {
        precondition(Thread.isMainThread)
        guard let token = connected[endpoint]?.token else { return nil }
        return { [weak self] in self?.deliver(connection: token, status: status, a: a, b: b, packetTicks: 0) }
    }
    #endif
    fileprivate func deliver(connection: UInt, status: UInt8, a: UInt8, b: UInt8, packetTicks: UInt64) {
        guard let identity = connectionOwners[connection] else { return }
        let receipt = ProcessInfo.processInfo.systemUptime
        let time = MIDIClockTimestamp.at(packetTicks: packetTicks, numer: Self.timebase.numer,
                                         denom: Self.timebase.denom,
                                         receipt: receipt)
        let fromPacket = MIDIClockTimestamp.isPacketBacked(packetTicks: packetTicks, numer: Self.timebase.numer,
                                                           denom: Self.timebase.denom, receipt: receipt)
        onSourceEvent?(identity,status,a,b,time,fromPacket); onEvent?(status,a,b)
    }
    func stop() {
        precondition(Thread.isMainThread)
        refreshWork?.cancel(); refreshWork=nil; poll?.invalidate(); poll=nil
        let previous = connected
        // Revoke every queued delivery before callbacks can reenter start().
        connected.removeAll(); connectionOwners.removeAll(); sources=[]
        if port != 0 { MIDIPortDispose(port); port=0 }
        if client != 0 { MIDIClientDispose(client); client=0 }
        for connection in previous.values { onDisconnect?(connection.identity) }
    }
    deinit { refreshWork?.cancel(); poll?.invalidate(); if port != 0 { MIDIPortDispose(port) }; if client != 0 { MIDIClientDispose(client) } }
}
