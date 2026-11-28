import Foundation

/// One stereo hardware output pair on the selected audio device.
///
/// Pairs are derived from the output channel count the audio device reports.
struct FlexOutputPair: Hashable, Identifiable {
    /// Reporting bound. A device advertising more pairs than this is truncated
    /// rather than trusted, so a malformed driver cannot grow the UI or report.
    static let maximumPairs = 16
    let index: Int
    var id: Int { index }
    var firstChannel: Int { index * 2 + 1 }
    var secondChannel: Int { index * 2 + 2 }
    var title: String { "Output \(firstChannel)–\(secondChannel)" }
}

/// Why a requested destination cannot be used on the selected device. A stale
/// pair is reported instead of being replaced, so a saved preference can never
/// silently route a sound to a different output.
enum FlexRouteState: Equatable {
    case available(FlexOutputPair)
    case monoDevice
    case noOutputs
    case pairUnavailable(Int)
    case deviceUnavailable

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    /// Performer-facing explanation. No device identifier, path or plug-in state.
    var message: String {
        switch self {
        case .available(let pair):
            return "\(pair.title) is available."
        case .monoDevice:
            return "This device reports one output channel, so it has no stereo pair. StageKeys mixes to the system output."
        case .noOutputs:
            return "This device reports no output channels. Choose another output or refresh Audio Devices."
        case .pairUnavailable(let index):
            return "\(FlexOutputPair(index: index).title) is not available on this device. Choose an available pair; StageKeys does not substitute another one."
        case .deviceUnavailable:
            return "The selected audio device does not report an output channel count. Refresh Audio Devices or choose another output."
        }
    }
}

enum FlexRouting {
    /// Usable stereo pairs from a device's reported output channel count. An
    /// odd trailing channel cannot carry a stereo pair by itself.
    static func pairs(channels: UInt32) -> [FlexOutputPair] {
        let usable = min(FlexOutputPair.maximumPairs, Int(channels / 2))
        return (0..<usable).map(FlexOutputPair.init(index:))
    }

    /// Output channels left over after pairing them all.
    static func unpairedChannels(_ channels: UInt32) -> Int { Int(channels % 2) }

    /// Resolve a requested pair index against the selected device. `nil` channels
    /// means the device's capability is unknown, which is reported as such.
    static func state(pair index: Int, channels: UInt32?) -> FlexRouteState {
        guard let channels else { return .deviceUnavailable }
        if channels == 0 { return .noOutputs }
        if channels == 1 { return .monoDevice }
        guard index >= 0 else { return .pairUnavailable(0) }
        let pairs = pairs(channels: channels)
        guard pairs.indices.contains(index) else { return .pairUnavailable(index) }
        return .available(pairs[index])
    }

    /// Bounded one-line capability summary for Settings and diagnostics.
    static func summary(channels: UInt32) -> String {
        let pairs = pairs(channels: channels)
        guard !pairs.isEmpty else {
            return channels == 0 ? "No output channels reported" : "One output channel; no stereo pair"
        }
        let listed = pairs.prefix(4).map(\.title).joined(separator: ", ")
        let more = pairs.count > 4 ? ", +\(pairs.count - 4) more" : ""
        let unpaired = unpairedChannels(channels)
        return "\(pairs.count) stereo pair\(pairs.count == 1 ? "" : "s"): \(listed)\(more)" +
            (unpaired == 1 ? " · 1 unpaired channel" : "")
    }
}

enum FlexRoutingMode: String, Codable, CaseIterable, Identifiable {
    case mono, stereo, perSound

    var id: Self { self }

    var title: String {
        switch self {
        case .mono: return "Mono Keys · Mono Pad"
        case .stereo: return "Stereo Keys · Stereo Pad"
        case .perSound: return "Per-Sound Routing · Stereo Pad"
        }
    }
}

/// Bus 0 is the keys mix, bus 1 is the tonic pad, and additional buses
/// correspond to stereo output pairs. Shared effect returns stay with keys.
struct FlexOutputLayout: Equatable {
    let mode: FlexRoutingMode
    let channels: UInt32

    init?(mode: FlexRoutingMode?, channels: UInt32?) {
        guard let mode, let channels, channels >= (mode == .mono ? 2 : 4) else { return nil }
        self.mode = mode
        self.channels = min(channels, UInt32(FlexOutputPair.maximumPairs * 2))
    }

    var busCount: Int { mode == .perSound ? Int(channels / 2) : 2 }

    var keysPairs: [FlexOutputPair] {
        FlexRouting.pairs(channels: channels).prefix(busCount).filter { $0.index != 1 }
    }

    func bus(forSoundPair pair: Int?) -> Int {
        guard let pair, mode == .perSound, pair >= 2, pair < busCount else { return 0 }
        return pair
    }

    /// Crosspoint coordinates use zero-based, interleaved channel indices.
    func crosspoints(_ visit: (Int, Int, Float) throws -> Void) rethrows {
        if mode == .mono {
            for input in 0..<4 { try visit(input, input / 2, 0.5) }
        } else {
            for channel in 0..<(busCount * 2) { try visit(channel, channel, 1) }
        }
    }
}

#if os(macOS)
import AVFoundation
import AudioToolbox

enum FlexRoutingError: LocalizedError {
    case componentUnavailable, status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .componentUnavailable: return "The Core Audio output router is unavailable."
        case .status(let status): return "Core Audio could not configure the outputs (error \(status))."
        }
    }
}

final class FlexOutputMatrix {
    let unit: AVAudioUnit
    let layout: FlexOutputLayout

    init(layout: FlexOutputLayout) throws {
        self.layout = layout
        let description = AudioComponentDescription(
            componentType: kAudioUnitType_Mixer, componentSubType: kAudioUnitSubType_MatrixMixer,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        )
        // This is a system in-process unit, never a user-selected plug-in.
        // Its completion is delivered off the audio and main threads.
        let completed = DispatchSemaphore(value: 0)
        var result: AVAudioUnit?
        AVAudioUnit.instantiate(with: description, options: []) { unit, _ in
            result = unit
            completed.signal()
        }
        guard completed.wait(timeout: .now() + 2) == .success, let result else {
            throw FlexRoutingError.componentUnavailable
        }
        unit = result
        var buses = UInt32(layout.busCount)
        try Self.check(AudioUnitSetProperty(unit.audioUnit, kAudioUnitProperty_ElementCount,
            kAudioUnitScope_Input, 0, &buses, UInt32(MemoryLayout<UInt32>.size)))
    }

    static func format(sampleRate: Double, channels: UInt32) -> AVAudioFormat? {
        if channels == 2 { return AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels) }
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels) else { return nil }
        return AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw FlexRoutingError.status(status) }
    }

    /// The system unit clears levels when its render resources are reallocated.
    /// Apply after engine.prepare() and before each engine.start().
    func activate() throws {
        let audioUnit = unit.audioUnit
        func set(_ scope: AudioUnitScope, _ element: UInt32, _ value: Float,
                 parameter: AudioUnitParameterID = kMatrixMixerParam_Volume) throws {
            try Self.check(AudioUnitSetParameter(audioUnit, parameter, scope, element, value, 0))
        }
        try set(kAudioUnitScope_Global, UInt32.max, 1)
        for bus in 0..<layout.busCount {
            try set(kAudioUnitScope_Input, UInt32(bus), 1, parameter: kMatrixMixerParam_Enable)
        }
        for input in 0..<(layout.busCount * 2) { try set(kAudioUnitScope_Input, UInt32(input), 1) }
        for output in 0..<layout.channels { try set(kAudioUnitScope_Output, output, 1) }
        try layout.crosspoints { input, output, gain in
            try set(kAudioUnitScope_Global, UInt32(input << 16 | output), gain)
        }
    }
}
#endif
