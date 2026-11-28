import Foundation
import AVFoundation
import AudioToolbox
#if os(macOS)
import CoreAudio
#endif

struct AudioOutputDevice: Identifiable, Equatable {
    var id: UInt32
    var name: String
    var channels: UInt32
    var channelCountKnown = true
    var reportedChannels: UInt32? { channelCountKnown ? channels:nil }
    static func selectedChannels(in devices:[AudioOutputDevice],id:UInt32?,name:String?) -> UInt32? {
        // An identified but absent device is stale, never another route.
        if let id {return devices.first(where:{$0.id==id})?.reportedChannels}
        if let name,!name.isEmpty {return devices.first(where:{$0.name==name})?.reportedChannels}
        return devices.count==1 ? devices[0].reportedChannels:nil
    }
}
struct AudioDeviceStatus: Equatable {
    var deviceID: UInt32?
    var name: String
    var sampleRate: Double
    var bufferFrames: UInt32
    var minimumBufferFrames: UInt32
    var maximumBufferFrames: UInt32
    var canSetBuffer: Bool
    var bufferMilliseconds: Double { sampleRate > 0 ? Double(bufferFrames) * 1000 / sampleRate : 0 }
}

/// Reported, not measured: the selected device's buffer plus Core Audio's
/// presentation latency. Physical key-to-speaker latency also includes MIDI
/// delivery and the instrument's own latency, which need a hardware loopback
/// measurement; publish those separately in the device/buffer matrix.
struct AudioLatencyChain: Equatable {
    var deviceName: String
    var sampleRate: Double
    var bufferFrames: UInt32
    var bufferMilliseconds: Double
    var presentationLatencyMilliseconds: Double
    var totalMilliseconds: Double { bufferMilliseconds + presentationLatencyMilliseconds }
}
enum AudioDeviceError: LocalizedError {
    case unavailable, unsupported, offline, invalidBuffer, invalidInventory, status(OSStatus), resumeFailed(Error)
    /// Numeric code only. A raw AVFAudio/Core Audio description can contain
    /// private paths or device details and is not actionable during a set.
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The selected audio output is unavailable. Choose another output in Audio Settings, then retry."
        case .unsupported: return "This platform manages the audio output through system route controls."
        case .offline: return "Audio-device settings cannot change during offline rendering."
        case .invalidInventory: return "The audio output list could not be read safely. Refresh Audio Devices, then retry."
        case .invalidBuffer: return "This buffer size is not supported by the selected audio device. Choose a supported size, then retry."
        case .status(let code): return "The audio-device operation failed (error \(code)). Choose another output or refresh the device list, then retry."
        case .resumeFailed(let cause):
            let code = (cause as NSError).code
            return "The audio engine could not resume after the device change (error \(code)). Choose another output in Audio Settings, then start audio. Copy Support Diagnostics before reporting this problem."
        }
    }
}

/// Main-thread output-only controls. Never accesses the input node, requests
/// microphone access, or changes the system default output. macOS buffer frame
/// size belongs to the selected hardware device and can affect other clients.
final class AudioDeviceController {
    private let engine: AVAudioEngine
    var prepareOutput: (() throws -> Void)?
    #if DEBUG
    // Simulate accepted control-thread transactions without touching hardware.
    var debugSelect: ((UInt32) throws -> Void)?
    var debugBuffer: ((UInt32) throws -> Void)?
    var debugOutputUID: (() throws -> String?)?
    #endif
    init(engine: AVAudioEngine) { self.engine = engine }
    private func assertOnline() throws {
        precondition(Thread.isMainThread)
        guard !engine.isInManualRenderingMode else { throw AudioDeviceError.offline }
    }
    /// Read the hardware buffer without enumerating devices or reading their
    /// names. Offline rendering and unavailable routes have no hardware value.
    func diagnosticBufferFrames() -> UInt32? {
        guard Thread.isMainThread, !engine.isInManualRenderingMode else { return nil }
        #if os(macOS)
        guard let device = try? currentDevice() else { return nil }
        return try? Self.scalar(device, kAudioDevicePropertyBufferFrameSize, default: UInt32(0))
        #else
        let session = AVAudioSession.sharedInstance()
        return UInt32(exactly: (session.ioBufferDuration * session.sampleRate).rounded())
        #endif
    }
    #if os(macOS)
    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func scalar<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                  default initial: T) throws -> T {
        var property = address(selector)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let code = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0)
        }
        guard code == noErr else { throw AudioDeviceError.status(code) }
        return value
    }
    private static func name(_ device: AudioDeviceID) throws -> String {
        var property = address(kAudioObjectPropertyName)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let code = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value)
        guard code == noErr else { throw AudioDeviceError.status(code) }
        return value?.takeRetainedValue() as String? ?? "Audio Output"
    }
    /// Control-thread allocation only. A changing device may invalidate the
    /// queried size; errors leave the caller's current route untouched.
    private static func propertyData(_ object: AudioObjectID, property: inout AudioObjectPropertyAddress) throws -> Data {
        var size: UInt32 = 0
        var code = AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size)
        guard code == noErr else { throw AudioDeviceError.status(code) }
        guard size <= AudioDeviceInventoryData.maximumBytes else { throw AudioDeviceError.invalidInventory }
        guard size > 0 else { return Data() }
        let capacity = size
        let allocation = UnsafeMutableRawPointer.allocate(byteCount: Int(capacity), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { allocation.deallocate() }
        allocation.initializeMemory(as: UInt8.self, repeating: 0, count: Int(capacity))
        code = AudioObjectGetPropertyData(object, &property, 0, nil, &size, allocation)
        guard code == noErr else { throw AudioDeviceError.status(code) }
        guard size <= capacity else { throw AudioDeviceError.invalidInventory }
        return Data(bytes: allocation, count: Int(size))
    }
    private static func outputChannels(_ device: AudioDeviceID) throws -> UInt32 {
        var property = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeOutput)
        return try AudioDeviceInventoryData.outputChannels(propertyData(device, property: &property))
    }
    static func availableOutputs() throws -> [AudioOutputDevice] {
        var property = address(kAudioHardwarePropertyDevices)
        let devices = try AudioDeviceInventoryData.deviceIDs(propertyData(AudioObjectID(kAudioObjectSystemObject), property: &property))
        return devices.compactMap { device in
            // Hotplug races can remove a single endpoint during enumeration.
            guard let channels = try? outputChannels(device), channels > 0,
                  let title = try? name(device) else { return nil }
            return AudioOutputDevice(id: device, name: title, channels: channels)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private func currentDevice() throws -> AudioDeviceID {
        guard let unit = engine.outputNode.audioUnit else { throw AudioDeviceError.unavailable }
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let code = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size)
        guard code == noErr, device != kAudioObjectUnknown else { throw AudioDeviceError.status(code) }
        return device
    }
    func status() throws -> AudioDeviceStatus {
        try assertOnline()
        let device = try currentDevice()
        let rate = try Self.scalar(device, kAudioDevicePropertyNominalSampleRate, default: Double(0))
        let frames = try Self.scalar(device, kAudioDevicePropertyBufferFrameSize, default: UInt32(0))
        let range = try Self.scalar(device, kAudioDevicePropertyBufferFrameSizeRange, default: AudioValueRange())
        var property = Self.address(kAudioDevicePropertyBufferFrameSize)
        var settable = DarwinBoolean(false)
        let code = AudioObjectIsPropertySettable(device, &property, &settable)
        return AudioDeviceStatus(deviceID: device, name: try Self.name(device), sampleRate: rate, bufferFrames: frames,
                                 minimumBufferFrames: UInt32(max(0, range.mMinimum)), maximumBufferFrames: UInt32(max(0, range.mMaximum)),
                                 canSetBuffer: code == noErr && settable.boolValue)
    }
    static func uid(_ device: UInt32) throws -> String {
        var property = address(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let code = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value)
        guard code == noErr, let value else { throw AudioDeviceError.status(code) }
        return value.takeRetainedValue() as String
    }
    func outputUID() throws -> String? {
        #if DEBUG
        if let read = debugOutputUID { return try read() }
        #endif
        return try Self.uid(currentDevice())
    }
    /// Output channels the selected device reports. Read-only: it never starts
    /// audio, changes the route or allocates on the render thread. Offline
    /// rendering has no hardware device and reports `offline`.
    func outputChannelCount() throws -> UInt32 {
        try assertOnline()
        return try Self.outputChannels(currentDevice())
    }
    func select(uid: String) throws {
        guard let device = try Self.availableOutputs().first(where: { (try? Self.uid($0.id)) == uid }) else { throw AudioDeviceError.unavailable }
        try select(deviceID: device.id)
    }
    func select(deviceID: UInt32) throws {
        #if DEBUG
        if let select = debugSelect { try select(deviceID); return }
        #endif
        try assertOnline()
        guard try Self.availableOutputs().contains(where: { $0.id == deviceID }) else { throw AudioDeviceError.unavailable }
        guard let unit = engine.outputNode.audioUnit else { throw AudioDeviceError.unavailable }
        let previous = try currentDevice()
        if previous == deviceID { return }
        try transaction(change: {
            var device = deviceID
            let code = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                            &device, UInt32(MemoryLayout<AudioDeviceID>.size))
            guard code == noErr else { throw AudioDeviceError.status(code) }
        }, rollback: {
            var device = previous
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                 &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        })
    }
    func buffer(frameCount: UInt32) throws {
        #if DEBUG
        if let buffer = debugBuffer { try buffer(frameCount); return }
        #endif
        try assertOnline()
        let current = try status()
        guard current.canSetBuffer, frameCount >= current.minimumBufferFrames,
              frameCount <= current.maximumBufferFrames, frameCount > 0,
              let device = current.deviceID else { throw AudioDeviceError.invalidBuffer }
        if current.bufferFrames == frameCount { return }
        try transaction(change: {
            var property = Self.address(kAudioDevicePropertyBufferFrameSize)
            var value = frameCount
            let code = AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
            guard code == noErr else { throw AudioDeviceError.status(code) }
        }, rollback: {
            var property = Self.address(kAudioDevicePropertyBufferFrameSize)
            var value = current.bufferFrames
            AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        })
    }
    #else
    static func availableOutputs() throws -> [AudioOutputDevice] {
        let session = AVAudioSession.sharedInstance()
        return session.currentRoute.outputs.enumerated().map {
            AudioOutputDevice(id: UInt32($0.offset), name: $0.element.portName, channels: UInt32($0.element.channels?.count ?? 0), channelCountKnown: $0.element.channels != nil)
        }
    }
    func status() throws -> AudioDeviceStatus {
        try assertOnline()
        let session = AVAudioSession.sharedInstance()
        let rate = session.sampleRate
        return AudioDeviceStatus(deviceID: nil, name: session.currentRoute.outputs.map(\.portName).joined(separator: ", "),
                                 sampleRate: rate, bufferFrames: UInt32(max(0, (session.ioBufferDuration * rate).rounded())),
                                 minimumBufferFrames: 32, maximumBufferFrames: 4096, canSetBuffer: rate > 0)
    }
    func outputUID() throws -> String? { nil }
    /// The system route owns the hardware channels on iOS; report only what the
    /// active route publishes instead of guessing a device pair.
    func outputChannelCount() throws -> UInt32 {
        try assertOnline()
        return AVAudioSession.sharedInstance().currentRoute.outputs.reduce(0) { total, output in
            total + UInt32(clamping: output.channels?.count ?? 0)
        }
    }
    func select(uid: String) throws { throw AudioDeviceError.unsupported }
    func select(deviceID: UInt32) throws { try assertOnline(); throw AudioDeviceError.unsupported }
    /// iOS grants a preference rather than a guarantee; refresh status afterward.
    func buffer(frameCount: UInt32) throws {
        try assertOnline()
        let session = AVAudioSession.sharedInstance()
        guard session.sampleRate > 0, (32...4096).contains(frameCount) else { throw AudioDeviceError.invalidBuffer }
        let previous = session.preferredIOBufferDuration
        try transaction(change: {
            try session.setPreferredIOBufferDuration(Double(frameCount) / session.sampleRate)
        }, rollback: { try? session.setPreferredIOBufferDuration(previous) })
    }
    #endif
    /// Reported output chain for the published latency matrix. Available on both
    /// platforms so diagnostics can compare requested and granted buffers.
    func latency() throws -> AudioLatencyChain {
        try assertOnline()
        let status = try status()
        let reported = engine.outputNode.presentationLatency
        return AudioLatencyChain(deviceName: status.name, sampleRate: status.sampleRate,
                                 bufferFrames: status.bufferFrames, bufferMilliseconds: status.bufferMilliseconds,
                                 presentationLatencyMilliseconds: reported.isFinite ? max(0, reported) * 1000 : 0)
    }
    private func transaction(change: () throws -> Void, rollback: () -> Void) throws {
        let wasRunning = engine.isRunning
        let volume = engine.mainMixerNode.outputVolume
        if wasRunning { engine.stop() }
        do {
            try change()
            if wasRunning { engine.prepare(); try prepareOutput?(); try engine.start() }
            engine.mainMixerNode.outputVolume = volume
        } catch {
            let originalError = error
            rollback()
            if wasRunning && !engine.isRunning {
                do { engine.prepare(); try prepareOutput?(); try engine.start() }
                catch { throw AudioDeviceError.resumeFailed(error) }
            }
            engine.mainMixerNode.outputVolume = volume
            throw originalError
        }
    }
}

/// Parses copied Core Audio property bytes, never follows mData pointers. The
/// one-MiB property bound is an inventory safety budget, not a channel limit.
enum AudioDeviceInventoryData {
    static let maximumBytes: UInt32 = 1_048_576
    static func deviceIDs(_ data: Data) throws -> [UInt32] {
        guard data.count <= Int(maximumBytes), data.count % MemoryLayout<UInt32>.size == 0 else { throw AudioDeviceError.invalidInventory }
        return data.withUnsafeBytes { bytes in
            var seen = Set<UInt32>()
            return stride(from: 0, to: bytes.count, by: MemoryLayout<UInt32>.size).compactMap { offset in
                let id = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                return id != 0 && seen.insert(id).inserted ? id : nil
            }
        }
    }
    static func outputChannels(_ data: Data) throws -> UInt32 {
        guard data.count <= Int(maximumBytes), data.count >= MemoryLayout<UInt32>.size else { throw AudioDeviceError.invalidInventory }
        return try data.withUnsafeBytes { bytes in
            let count = bytes.loadUnaligned(as: UInt32.self)
            if count == 0 { return 0 }
            let offset = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers)!
            let stride = MemoryLayout<AudioBuffer>.stride
            guard bytes.count >= offset, Int(count) <= (bytes.count - offset) / stride else { throw AudioDeviceError.invalidInventory }
            var total: UInt64 = 0
            for index in 0..<Int(count) {
                total += UInt64(bytes.loadUnaligned(fromByteOffset: offset + index * stride, as: UInt32.self))
                guard total <= UInt32.max else { throw AudioDeviceError.invalidInventory }
            }
            return UInt32(total)
        }
    }
}
