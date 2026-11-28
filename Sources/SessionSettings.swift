import Foundation
/// Persisted metronome controls. The engine owns scheduling; this type validates
/// every value before launch so an edited `settings.json` cannot change bounds.
struct MetronomeSettings: Codable, Equatable {
    static let presets = ["Click", "Woodblock"]
    static let subdivisionLabels = ["Beats", "Eighths", "Triplets", "Sixteenths"]
    /// The engine caps the click at this peak amplitude before output headroom.
    static let peakAmplitude: Float = 0.2
    var visible = true
    var preset = 0
    var level: Float = 0.6
    var beatVelocity: Float = 0.7
    var downbeatEnabled = true
    var downbeatVelocity: Float = 1
    var beatsPerBar = 4
    var accentEvery = 0
    var subdivision = 1
    var followsMaster = true
    /// Number of bars played by the Count In action. Zero hides the action.
    var countInBars = 1
    /// Follow external MIDI Clock instead of the internal tempo scheduler.
    var followsMIDIClock = false
    enum CodingKeys: String, CodingKey { case visible,preset,level,beatVelocity,downbeatEnabled,downbeatVelocity,beatsPerBar,accentEvery,subdivision,followsMaster,countInBars,followsMIDIClock }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        preset = try c.decodeIfPresent(Int.self, forKey: .preset) ?? 0
        level = try c.decodeIfPresent(Float.self, forKey: .level) ?? 0.6
        beatVelocity = try c.decodeIfPresent(Float.self, forKey: .beatVelocity) ?? 0.7
        downbeatEnabled = try c.decodeIfPresent(Bool.self, forKey: .downbeatEnabled) ?? true
        downbeatVelocity = try c.decodeIfPresent(Float.self, forKey: .downbeatVelocity) ?? 1
        beatsPerBar = try c.decodeIfPresent(Int.self, forKey: .beatsPerBar) ?? 4
        accentEvery = try c.decodeIfPresent(Int.self, forKey: .accentEvery) ?? 0
        subdivision = try c.decodeIfPresent(Int.self, forKey: .subdivision) ?? 1
        followsMaster = try c.decodeIfPresent(Bool.self, forKey: .followsMaster) ?? true
        countInBars = try c.decodeIfPresent(Int.self, forKey: .countInBars) ?? 1
        followsMIDIClock = try c.decodeIfPresent(Bool.self, forKey: .followsMIDIClock) ?? false
    }
    func validate() -> Bool {
        MetronomeSettings.presets.indices.contains(preset) && level.isFinite && (0...1).contains(level) && beatVelocity.isFinite && (0...1).contains(beatVelocity) && downbeatVelocity.isFinite && (0...1).contains(downbeatVelocity) && (1...16).contains(beatsPerBar) && (0...16).contains(accentEvery) && (1...4).contains(subdivision) && (0...8).contains(countInBars)
    }
    /// Nil means silent. The value is an engine peak, not a measured output level.
    var levelDBFS: Float? { level > 0 ? Float(20 * log10(Double(max(0.0001, level * MetronomeSettings.peakAmplitude)))) : nil }
    var beatVelocityLabel: String { "\(Int(beatVelocity * 127))" }
    var downbeatVelocityLabel: String { "\(Int(downbeatVelocity * 127))" }
}
/// Converts 24-pulse-per-quarter MIDI Clock timestamps into a smoothed tempo.
/// Timestamps are monotonic seconds. A reset is required after Start; Continue
/// also resets the measurement window because song position is not inferred.
struct MIDIClockTempo {
    static let pulsesPerQuarter = 24
    private(set) var tempo: Double?
    private var lastTime: Double?
    private var elapsed = 0.0
    private var pulses = 0
    mutating func reset() { lastTime = nil; elapsed = 0; pulses = 0; tempo = nil }
    mutating func tick(at time: Double) -> Double? {
        guard time.isFinite, time >= 0 else { return nil }
        defer { lastTime = time }
        guard let previous = lastTime else { return nil }
        let delta = time - previous
        guard delta >= 0.001, delta <= 1 else {
            // Discard the partial window; a later tick must not combine
            // measurements from opposite sides of a clock gap.
            elapsed = 0; pulses = 0
            return nil
        }
        elapsed += delta
        pulses += 1
        guard pulses >= Self.pulsesPerQuarter else { return nil }
        let measured = 60 / elapsed
        elapsed = 0; pulses = 0
        guard measured.isFinite, (20...300).contains(measured) else { return nil }
        let smoothed = tempo.map { $0 + (measured - $0) * 0.25 } ?? measured
        tempo = smoothed
        return smoothed
    }
}
/// Dates a received MIDI clock pulse.
///
/// CoreMIDI stamps each packet in mach absolute host ticks; a driver may also send
/// 0, meaning "as soon as possible". The clock path measures monotonic seconds —
/// the same timebase `ProcessInfo.systemUptime` reads — so the driver's stamp can
/// date the pulse instead of main-queue delivery. Issue #108 records why this
/// matters: receipt times add the delivery delay to every interval, which biases
/// the measured tempo, and a burst of queued main-thread work adds it unevenly.
///
/// A stamp is trusted only inside `maximumLatency` of the receipt, so a driver on
/// another epoch falls back to the receipt time instead of reporting a tempo that
/// never happened.
enum MIDIClockTimestamp {
    static let maximumLatency = 5.0
    /// Host ticks to monotonic seconds; nil when the stamp or timebase is unusable.
    static func seconds(hostTicks: UInt64, numer: UInt32, denom: UInt32) -> Double? {
        guard hostTicks > 0, numer > 0, denom > 0 else { return nil }
        let value = Double(hostTicks) * Double(numer) / Double(denom) / 1_000_000_000
        return value.isFinite && value > 0 ? value : nil
    }
    /// The pulse time the metronome and the tempo smoother should use.
    static func at(packetTicks: UInt64, numer: UInt32, denom: UInt32, receipt: Double) -> Double {
        guard let packet = seconds(hostTicks: packetTicks, numer: numer, denom: denom),
              receipt.isFinite, abs(packet - receipt) <= maximumLatency else { return receipt }
        return packet
    }
    /// Whether `at(...)` used the driver's stamp rather than the receipt time. Packet
    /// and receipt timing measure different intervals, so a tempo window may not mix
    /// the two; the caller resets its window when this flips.
    static func isPacketBacked(packetTicks: UInt64, numer: UInt32, denom: UInt32, receipt: Double) -> Bool {
        guard let packet = seconds(hostTicks: packetTicks, numer: numer, denom: denom),
              receipt.isFinite, abs(packet - receipt) <= maximumLatency else { return false }
        return true
    }
}
struct SessionSettings: Codable {
    var selectedPatchID: UUID?
    var activeSnapshotID: UUID?
    var notesMode: Bool?
    var modWheel: Float?
    var master: Float = 0.7
    var reverb: Float = 22
    var sharedHallReturn:Float?
    var transition: Float = 1.5
    var midiChannel = -1
    var primarySourceID: Int32?
    var secondarySourceID: Int32?
    var secondaryChannel: Int?
    var velocityMinimum: Int?
    var velocityMaximum: Int?
    var sourceNames: [Int32:String]?
    var disableSilent = false
    var showRanges = true
    var tonicGain: Float = 0.32
    var tonicBrightness: Float = 0.7
    var tonicShimmer: Float = 0
    var audioOutputUID: String?
    var activeSetlistID: UUID?
    var tonicSound:ExternalSound?
    var tonicVelocitySelector:Bool?
    var tonicTimbre:Int?
    var tonicLastRoot:Int?
    var tonicLocked:Bool?
    var tonicCrossover:Float?
    var tonicVoicing: TonicVoicing?
    // Appended after the original fields so the memberwise initializer keeps the
    // existing argument order; older settings files decode without them.
    var metronomeEnabled: Bool?
    var audioBufferFrames: Int?
    var metronomeSettings: MetronomeSettings? = nil
    /// Tempo shared by patches whose tempo is not locked to the patch.
    var liveTempo: Double?
    var keyboardPlayable: Bool?
    var showPlayedNotes: Bool?
    var dynamicMIDIRanges: Bool?
    var showSoundMeters: Bool?
    var outputRoutingMode: FlexRoutingMode?
    func validate() -> Bool {
        (tonicCrossover.map{$0.isFinite && (0.05...20).contains($0)} ?? true) && (sharedHallReturn.map{$0.isFinite && (0...1).contains($0)} ?? true) && (0..<12).contains(tonicTimbre ?? 0) && (0..<12).contains(tonicLastRoot ?? 0) && (tonicSound == nil || tonicSound?.kind == .samplerPreset) && (audioBufferFrames.map { (0...8192).contains($0) } ?? true) && (audioOutputUID?.utf8.count ?? 0) <= 4096 && (modWheel.map { $0.isFinite && (0...1).contains($0) } ?? true) && (-1...15).contains(secondaryChannel ?? -1) && (0...127).contains(velocityMinimum ?? 0) && ((velocityMinimum ?? 0)...127).contains(velocityMaximum ?? 127) && (sourceNames?.count ?? 0) <= 512 && master.isFinite && (0...1).contains(master) && reverb.isFinite && (0...65).contains(reverb) && transition.isFinite && (0...15).contains(transition) && (-1...15).contains(midiChannel) && tonicGain.isFinite && (0...1).contains(tonicGain) && tonicBrightness.isFinite && (0...1).contains(tonicBrightness) && tonicShimmer.isFinite && (0...1).contains(tonicShimmer) && (metronomeSettings?.validate() ?? true) && (liveTempo.map { $0.isFinite && (PatchTransposition.minimumTempo...PatchTransposition.maximumTempo).contains($0) } ?? true)
    }
}
