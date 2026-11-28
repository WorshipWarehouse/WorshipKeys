import AVFoundation

/// DEBUG-only hosted-sampler teardown evidence (#192). Enumerated/numeric facts
/// only: no plug-in state, sample payload, path, device or session data.
struct SamplerTeardownRecord: Codable, Equatable {
    enum Phase: String, Codable {
        case attached, retired, truncated, purged, releasedBeforeRestart, retainedPastStop
    }
    let phase: Phase
    let channel: Int
    let generation: UInt64
    let engineRunning: Bool
    let retainedTail: Bool
    let attached: Bool
}

/// Explicit allowlist: never accepts session documents, device names/IDs, file paths,
/// MIDI messages, plug-in state or audio. Building a report does not transmit it.
struct SupportDiagnostics: Codable {
    let schemaVersion: Int
    let appVersion: String
    let appBuild: String
    let audioRunning: Bool
    let sampleRate: Double?
    let bufferFrames: UInt32?
    let reportedOutputLatencyMilliseconds: Double?
    let connectedMIDISources: Int
    let loadedSoundSlots: Int
    let limiterBypassed: Bool
    let audioCheckRecording: Bool
    let underrunCount: Int? // nil until measured; never report unmeasured zero.
    let latencyScope: String
    let lastAudioChangeFailure: AudioChangeDiagnostic?
    /// Stereo output pairs the selected device reports, or nil when its channel
    /// count is unknown. A count, never a device identifier or route name.
    let usableOutputPairs: Int?

    /// Present only in DEBUG builds; nil is omitted from the local report.
    let samplerTeardown: [SamplerTeardownRecord]?

    init(version: String, build: String, running: Bool, status: AudioDeviceStatus?, latency: AudioLatencyChain?,
         midiSources: Int, loadedSlots: Int, limiterBypassed: Bool, recording: Bool,
         lastAudioChangeFailure: AudioChangeDiagnostic? = nil, usableOutputPairs: Int? = nil,
         samplerTeardown: [SamplerTeardownRecord]? = nil) {
        schemaVersion = 1
        appVersion = String(version.prefix(64)); appBuild = String(build.prefix(64))
        audioRunning = running
        sampleRate = status.flatMap { $0.sampleRate.isFinite && $0.sampleRate > 0 ? $0.sampleRate : nil }
        bufferFrames = status?.bufferFrames
        reportedOutputLatencyMilliseconds = latency.flatMap { $0.totalMilliseconds.isFinite && $0.totalMilliseconds >= 0 ? $0.totalMilliseconds : nil }
        connectedMIDISources = max(0, midiSources); loadedSoundSlots = max(0, min(15, loadedSlots))
        self.limiterBypassed = limiterBypassed; audioCheckRecording = recording
        underrunCount = nil
        latencyScope = "Core Audio reported output chain; physical MIDI-to-speaker latency not measured"
        self.lastAudioChangeFailure = lastAudioChangeFailure
        self.usableOutputPairs = usableOutputPairs.map { max(0, min(FlexOutputPair.maximumPairs, $0)) }
        self.samplerTeardown = samplerTeardown?.isEmpty == true ? nil : samplerTeardown
    }
    func json() throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

final class OutputMeter {
    struct Reading: Equatable {
        var meterID: UUID? = nil
        var peak:Float=0,rms:Float=0
        var frames:UInt64=0,invalid:UInt64=0,overload:UInt64=0
        var peakDB:Float {peak>0 ? 20*log10(peak): -120}
        var rmsDB:Float {rms>0 ? 20*log10(rms): -120}
    }
    private let meterID = UUID()
    private let meter=sk_output_meter_create()!
    func append(_ buffer:AVAudioPCMBuffer) {
        guard let channels=buffer.floatChannelData,buffer.format.channelCount >= 2 else { return }
        sk_output_meter_process(meter,channels[0],channels[1],buffer.frameLength)
    }
    func read()->Reading {
        var r=Reading(meterID: meterID);sk_output_meter_read(meter,&r.peak,&r.rms,&r.frames,&r.invalid,&r.overload);return r
    }
    deinit{sk_output_meter_destroy(meter)}

}

/// Tracks counter increases between refreshes. The C meter counters are
/// cumulative, so reading the absolute values would leave a warning color on
/// screen after clean audio resumes.
struct MeterWarningState {
    private var meterID: UUID?
    private var lastInvalid: UInt64 = 0
    private var lastOverload: UInt64 = 0
    private(set) var invalid = false
    private(set) var overload = false

    mutating func update(_ reading: OutputMeter.Reading?) {
        guard let reading else {
            meterID = nil
            lastInvalid = 0
            lastOverload = 0
            invalid = false
            overload = false
            return
        }
        if reading.meterID != meterID {
            meterID = reading.meterID
            lastInvalid = 0
            lastOverload = 0
        }
        invalid = reading.invalid > lastInvalid
        overload = reading.overload > lastOverload
        lastInvalid = reading.invalid
        lastOverload = reading.overload
    }
}

/// Optional per-channel taps. Installation and removal run on the main queue;
/// the tap only writes lock-free counters through `OutputMeter`. No tap exists
/// while metering is disabled, so the default path has no callback overhead.
final class SoundMeterBank {
    private var mixers: [Int: AVAudioMixerNode] = [:]
    private var meters: [Int: OutputMeter] = [:]
    private var tapped: Set<Int> = []
    private(set) var enabled = false

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled {
            for (channel, mixer) in mixers { install(mixer, channel: channel) }
        } else {
            for (channel, mixer) in mixers { removeTap(mixer, channel: channel) }
            meters.removeAll()
        }
    }

    /// Keeps the current mixer even while metering is disabled, so enabling the
    /// option later can attach without rebuilding the audio graph.
    func attach(_ mixer: AVAudioMixerNode, channel: Int) {
        guard (0..<16).contains(channel) else { return }
        if let previous = mixers[channel], previous !== mixer {
            removeTap(previous, channel: channel)
        }
        mixers[channel] = mixer
        if enabled { install(mixer, channel: channel) }
    }

    func detach(channel: Int) {
        if let mixer = mixers[channel] { removeTap(mixer, channel: channel) }
        mixers.removeValue(forKey: channel)
        meters.removeValue(forKey: channel)
    }

    func detachAll() {
        for channel in Array(mixers.keys) { detach(channel: channel) }
    }

    func reading(channel: Int) -> OutputMeter.Reading? {
        guard enabled, let meter = meters[channel] else { return nil }
        return meter.read()
    }

    private func install(_ mixer: AVAudioMixerNode, channel: Int) {
        // AVAudioEngine raises when a tap is installed on a node that is not
        // attached to an engine. Leave the channel untracked so a later
        // `attach` can install once the node is part of the graph.
        guard !tapped.contains(channel), mixer.engine != nil else { return }
        let meter = meters[channel] ?? OutputMeter()
        meters[channel] = meter
        mixer.installTap(onBus: 0, bufferSize: 512, format: nil) { buffer, _ in
            meter.append(buffer)
        }
        tapped.insert(channel)
    }

    private func removeTap(_ mixer: AVAudioMixerNode, channel: Int) {
        guard tapped.remove(channel) != nil else { return }
        // Removing a tap from a node the graph already detached throws
        // `NULL != engine`; a detached node is not rendering, so nothing is left
        // to remove.
        guard mixer.engine != nil else { return }
        mixer.removeTap(onBus: 0)
    }

    deinit { detachAll() }
}

/// Copies a bounded take from an output tap. File I/O runs on its own queue;
/// instrument samples and library presets are never opened for writing.
final class AudioDiagnosticRecorder {
    struct Summary { let url:URL; let frames:AVAudioFramePosition; let sampleRate:Double }
    private let queue=DispatchQueue(label:"studio.stagekeys.audio-check",qos:.userInitiated)
    private let lock=NSLock()
    private var accepting=true
    private var pending=0
    private var submitted:AVAudioFramePosition=0
    private let limit:AVAudioFramePosition
    private let format:AVAudioFormat
    private let url:URL
    private var file:AVAudioFile?
    private var failure:Error?
    private let completion:(Result<Summary,Error>)->Void

    init(url:URL,format:AVAudioFormat,seconds:Double=30,completion:@escaping(Result<Summary,Error>)->Void)throws {
        guard seconds.isFinite,seconds>0,seconds<=30,format.commonFormat == .pcmFormatFloat32,!format.isInterleaved,(2...32).contains(format.channelCount) else{throw CocoaError(.fileWriteUnknown)}
        self.url=url;self.format=format;self.limit=AVAudioFramePosition((format.sampleRate*seconds).rounded());self.completion=completion
        // A diagnostic take preserves the engine's rate and floating-point output.
        file=try AVAudioFile(forWriting:url,settings:format.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
    }

    func append(_ buffer:AVAudioPCMBuffer) {
        lock.lock()
        guard accepting else{lock.unlock();return}
        guard buffer.format == format,buffer.frameLength>0,pending<32 else{
            lock.unlock();finish(error:NSError(domain:"StageKeysAudioCheck",code:1,userInfo:[NSLocalizedDescriptionKey:"The audio check could not keep up. No incomplete take should be used for comparison."]));return
        }
        let count=AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameLength),limit-submitted))
        guard count>0,let copy=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:count),let input=buffer.floatChannelData,let output=copy.floatChannelData else{lock.unlock();finish(error:CocoaError(.fileWriteUnknown));return}
        copy.frameLength=count
        for channel in 0..<Int(format.channelCount){memcpy(output[channel],input[channel],Int(count)*MemoryLayout<Float>.size)}
        pending+=1;submitted+=AVAudioFramePosition(count)
        let ended=submitted==limit
        // Schedule under the same lock as finish so every accepted block is
        // written before the file closes, including concurrent stop requests.
        queue.async { [self] in
            if failure==nil {do{try file?.write(from:copy)}catch{failure=error}}
            lock.lock();pending-=1;lock.unlock()
        }
        lock.unlock()
        if ended {finish()}
    }

    func finish(error:Error?=nil) {
        lock.lock();guard accepting else{lock.unlock();return};accepting=false
        let frames=submitted
        queue.async { [self] in
            let result:Result<Summary,Error>
            if let problem=error ?? failure {result = .failure(problem)}
            else {result = .success(Summary(url:url,frames:frames,sampleRate:format.sampleRate))}
            file=nil
            DispatchQueue.main.async {self.completion(result)}
        }
        lock.unlock()
    }
}

/// Opt-in fixed calibration. This measures an isolated graph, never the live mix.
enum InstrumentGainMatch {
    static let probeVelocity = 83
    static let peakStressVelocity = 127
    static let rmsWindowStartFrame = 4_800
    static let rmsWindowEndFrame = 24_000
    static let listeningReviewThresholdDB = 1.0
    static let readinessAttempts = 500
    static let readinessPollNanoseconds: UInt64 = 20_000_000

    struct TrimDraft {
        private(set) var undoTrim: Float?
        private(set) var canUndo = false
        private(set) var comparisonTrim: Float?
        private(set) var isComparing = false

        mutating func toggleComparison(current: Float?, proposed: Float) -> Float? {
            if isComparing {
                isComparing = false
                let original = comparisonTrim
                comparisonTrim = nil
                return original
            }
            comparisonTrim = current
            isComparing = true
            return proposed
        }

        mutating func apply(current: Float?, proposed: Float) -> Float {
            undoTrim = isComparing ? comparisonTrim : current
            canUndo = true
            isComparing = false
            comparisonTrim = nil
            return proposed
        }

        mutating func reset(current: Float?) -> Float? {
            undoTrim = isComparing ? comparisonTrim : current
            canUndo = true
            isComparing = false
            comparisonTrim = nil
            return nil
        }

        mutating func cancelComparison() -> Float? {
            guard isComparing else { return nil }
            isComparing = false
            let original = comparisonTrim
            comparisonTrim = nil
            return original
        }

        func committedValue(current:Float?)->Float? {
            isComparing ? comparisonTrim : current
        }

        mutating func undo() -> Float? {
            guard canUndo else { return nil }
            // Undo is a committed-draft action.  If the user invokes it while a
            // comparison is live, retire that preview before restoring history so
            // Confirm/Save cannot substitute the superseded comparison trim.
            isComparing = false
            comparisonTrim = nil
            canUndo = false
            let previous = undoTrim
            undoTrim = nil
            return previous
        }
    }

    struct Result:Equatable {
        let rmsDB:Double
        let peakDB:Double
        let trimDB:Float
        let peakLimited:Bool
        let targetDB:Double
        var probeNotes:[Int] = []
        var measuredVelocity = probeVelocity
        var peakStressVelocity = InstrumentGainMatch.peakStressVelocity
        var probeTempo:Double? = nil
        var repeatabilityDB:Double? = nil
        var confidenceWarning:String? = nil
        var outputRMSDB:Double {rmsDB+Double(trimDB)}
        var trimLimited:Bool {abs(outputRMSDB-targetDB)>0.01 && !peakLimited}
    }
    static func recommendation(rms:Double,peak:Double,targetDB:Double = -24,ceilingDB:Double = -9)throws->Result {
        guard rms.isFinite,peak.isFinite,rms>0.00001,peak>=rms,targetDB.isFinite,(-60 ... -6).contains(targetDB),ceilingDB.isFinite,(-24 ... -1).contains(ceilingDB) else{throw failure("No usable calibration signal. Check the instrument's playable range and preset.")}
        let rmsDB=20*log10(rms),peakDB=20*log10(peak),wanted=targetDB-rmsDB,allowed=ceilingDB-peakDB
        guard allowed >= -24 else{throw failure("The instrument output exceeds the calibration trim range. Lower its output and retry.")}
        return Result(rmsDB:rmsDB,peakDB:peakDB,trimDB:Float(max(-24,min(12,min(wanted,allowed)))),peakLimited:allowed<min(wanted,12),targetDB:targetDB)
    }
    static func retarget(_ result:Result,to targetDB:Double)throws->Result {
        var updated = try recommendation(rms:pow(10,result.rmsDB/20),peak:pow(10,result.peakDB/20),targetDB:targetDB)
        updated.probeNotes=result.probeNotes;updated.measuredVelocity=result.measuredVelocity;updated.peakStressVelocity=result.peakStressVelocity
        updated.probeTempo=result.probeTempo;updated.repeatabilityDB=result.repeatabilityDB;updated.confidenceWarning=result.confidenceWarning
        return updated
    }
    static func sameMeasurementInputs(_ original:Layer,_ updated:Layer)->Bool {
        var comparable=original
        comparable.channelSettings.outputTrimDB=updated.channelSettings.outputTrimDB
        return comparable==updated
    }
    static func repeatability(_ levels:[Double]) throws -> Double {
        guard levels.count >= 2, levels.allSatisfy({$0.isFinite && $0 > 0.00001}) else {throw failure("A calibration pass was silent or invalid. Check playable zones and slow attacks before applying trim.")}
        return 20*log10(levels.max()!/levels.min()!)
    }
    static func repeatabilityWarning(spreadDB:Double)throws->String? {
        guard spreadDB.isFinite,spreadDB>=0 else{throw failure("Calibration repeatability was invalid; no confidence warning can be reported.")}
        guard spreadDB>listeningReviewThresholdDB else{return nil}
        return "Repeated probes differ by more than 1 dB. This evolving or nondeterministic sound needs a listening comparison; the proposed trim is only an estimate."
    }
    private static func failure(_ message:String)->NSError {NSError(domain:"StageKeysGainMatch",code:1,userInfo:[NSLocalizedDescriptionKey:message])}

    static func waitForInstrumentReady(maxAttempts:Int=readinessAttempts,pollNanoseconds:UInt64=readinessPollNanoseconds,
                                       isReady:()->Bool,loadError:()->String?)async throws {
        guard maxAttempts>0 else{throw failure("The instrument readiness check was not configured.")}
        for _ in 0..<maxAttempts {
            try Task.checkCancellation()
            if let error=loadError(){throw failure(error)}
            if isReady(){return}
            try await Task.sleep(nanoseconds:pollNanoseconds)
        }
        try Task.checkCancellation()
        if let error=loadError(){throw failure(error)}
        guard isReady() else{throw failure("The instrument did not finish loading for calibration.")}
    }

    @MainActor static func measure(_ original:Layer,modulation:Float,targetDB:Double = -24,tempo:Double = 72)async throws->Result {
        guard original.loaded,original.midiDestinationID==nil else{throw failure("External MIDI devices cannot be measured by the app's audio engine.")}
        guard tempo.isFinite,(20...300).contains(tempo),targetDB.isFinite,(-60 ... -6).contains(targetDB) else{throw failure("Choose a valid target level and patch tempo before measuring.")}
        var layer=original;layer.gain=1;layer.muted=false;layer.channelSettings.outputTrimDB=nil
        let audio=AudioController();var loadError:String?
        audio.onError={loadError=$0};defer{audio.stop()}
        try audio.prepareOffline();audio.bypassMasterLimiter(true);audio.master(1);audio.space(0)
        audio.clock(tempo,false);audio.modulation(0,value:modulation);audio.configure(0,layer);audio.gain(0,1,seconds:0)
        if layer.external != nil {
            try await waitForInstrumentReady(isReady:{audio.externalRack?.unit(channel:0) != nil},loadError:{loadError})
        }
        var energy=0.0,count=0,peak=0.0,stressEnergy=0.0,stressCount=0,blocks=0
        func render(_ frames:Int,measure:Bool,stress:Bool=false)async throws {
            var position=0
            while position<frames {
                try Task.checkCancellation()
                let buffer=try audio.offlineBlock()
                guard let data=buffer.floatChannelData else{throw failure("The instrument did not provide floating-point audio.")}
                for i in 0..<Int(buffer.frameLength) {
                    for c in 0..<Int(buffer.format.channelCount) {
                        let sample=Double(data[c][i]);guard sample.isFinite else{throw failure("The instrument produced invalid audio during calibration.")}
                        peak=max(peak,abs(sample))
                        if measure && position+i>=rmsWindowStartFrame && position+i<rmsWindowEndFrame {energy+=sample*sample;count+=1}
                        if stress {stressEnergy+=sample*sample;stressCount+=1}
                    }
                }
                position+=Int(buffer.frameLength);blocks+=1
                if blocks%32==0 {await Task.yield()}
            }
        }
        try await render(4096,measure:false)
        let selected=[48,60,72].filter{(layer.low...layer.high).contains($0)}
        let notes=selected.isEmpty ? [(layer.low+layer.high)/2]:selected
        var passLevels:[Double]=[]
        for _ in 0..<2 {
            let before=energy, beforeCount=count
            for note in notes {
                audio.panic();try await render(4096,measure:false)
                let noteEnergy=energy,noteCount=count
                audio.noteOn(key:note,pitch:note,instrument:layer.instrument,layer:0,velocity:Float(probeVelocity)/127)
                try await render(28800,measure:true)
                guard count>noteCount,sqrt((energy-noteEnergy)/Double(count-noteCount))>0.00001 else {
                    throw failure("Calibration note MIDI \(note) was silent in the measured window. Choose a playable range or measure a slower sound separately.")
                }
                audio.noteOff(key:note,channel:0);try await render(14400,measure:false)
            }
            passLevels.append(sqrt((energy-before)/Double(count-beforeCount)))
        }
        audio.sustain(true,layers:[layer])
        for note in notes {audio.noteOn(key:note,pitch:note,instrument:layer.instrument,layer:0,velocity:Float(peakStressVelocity)/127);audio.noteOff(key:note,channel:0)}
        try await render(48000,measure:false,stress:true);audio.sustain(false,layers:[layer]);try await render(24000,measure:false)
        if let error=loadError{throw failure(error)}
        guard count>0 else{throw failure("No calibration audio was rendered.")}
        guard stressCount>0,sqrt(stressEnergy/Double(stressCount))>0.00001 else{throw failure("The maximum-velocity sustained chord was silent. Check playable zones and sustain behavior before applying trim.")}
        var result=try recommendation(rms:sqrt(energy/Double(count)),peak:peak,targetDB:targetDB)
        result.probeNotes=notes;result.measuredVelocity=probeVelocity;result.peakStressVelocity=peakStressVelocity
        result.probeTempo=tempo
        let spread=try repeatability(passLevels)
        result.repeatabilityDB=spread;result.confidenceWarning=try repeatabilityWarning(spreadDB:spread)
        return result
    }
}
