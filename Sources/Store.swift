import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import CryptoKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class PerformanceStore: ObservableObject {
    enum ImportReviewSource {case mainStage,ableton,nord}
    #if DEBUG
    static var debugMIDIOutputStartupError:Error?
    #endif
    @Published var setlist = Setlist()
    @Published var selected = 0
    @Published private(set) var effectPresets:[EffectPreset]=[]
    @Published private(set) var patchLoading = false
    private var patchLoadGeneration = UUID()
    @Published private(set) var started = false
    @Published private(set) var audioStartup: AudioStartupState = .stopped
    private var resumeTonicAfterAudioRecovery = false
    private var automaticAudioStartAllowed = true
    @Published var audioOutputs: [AudioOutputDevice] = []
    @Published var audioStatus: AudioDeviceStatus?
    @Published private(set) var outputRoutingMode: FlexRoutingMode?
    @Published private(set) var outputRoutingNotice: String?
    @Published var message: String?
    struct UnavailablePatchInstrument: Identifiable {
        let id: UUID
        let slot: Int
        let name: String
        let reason: String
    }
    @Published private(set) var unavailablePatchInstruments: [UnavailablePatchInstrument] = []
    func refreshUnavailablePatchInstruments(installed: [ExternalAUIdentity]? = nil) {
        let catalog = installed ?? ExternalInstrumentRack.instruments()
        let blocked = (try? ExternalInstrumentRack.blockedComponentIDs()) ?? []
        #if os(iOS)
        let mobile = true
        #else
        let mobile = false
        #endif
        unavailablePatchInstruments = patch.layers.enumerated().compactMap { index, layer in
            guard layer.external?.kind == .audioUnit, let component = layer.external?.component,
                  !blocked.contains(component.id),
                  let reason = ExternalAUCatalog.unavailableReason(for: component, installed: catalog, isMobile: mobile) else { return nil }
            return UnavailablePatchInstrument(id: layer.id, slot: index + 1, name: component.displayName, reason: reason)
        }
    }
    struct BlockedAudioUnit: Identifiable {
        let id: String
        let name: String
    }
    @Published private(set) var blockedAudioUnits: [BlockedAudioUnit] = []
    @Published private(set) var pluginRecoveryStatus: String?
    func refreshBlockedAudioUnits(includeCatalog: Bool = true) {
        do {
            let blocked = try ExternalInstrumentRack.blockedComponentIDs()
            var known = setlist.patches.flatMap { $0.layers.compactMap { $0.external?.component } }
            known += librarySounds.compactMap { $0.sound?.component }
            if let component = tonicSound?.component { known.append(component) }
            if includeCatalog && !blocked.isEmpty { known += ExternalInstrumentRack.instruments() }
            let names = Dictionary(known.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
            blockedAudioUnits = blocked.map { BlockedAudioUnit(id: $0, name: names[$0] ?? "Unavailable Audio Unit") }
                .sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            pluginRecoveryStatus = nil
        } catch {
            pluginRecoveryStatus = "Audio Unit recovery information could not be read or saved. Restore app storage access or your backup, then restart StageKeys. Existing blocks have not been cleared."
        }
    }
    @discardableResult
    func allowBlockedAudioUnit(_ id: String) -> Bool {
        do {
            try ExternalInstrumentRack.allowBlockedLoad(id)
            refreshBlockedAudioUnits(includeCatalog: false)
            refreshUnavailablePatchInstruments()
            message = "This instrument may load again. Retry audio or select it again. Other blocked instruments remain blocked."
            return true
        } catch { return reportPluginRecoveryError(error) }
    }
    @discardableResult
    func allowAllBlockedAudioUnits() -> Bool {
        do {
            try ExternalInstrumentRack.allowBlockedLoads()
            refreshBlockedAudioUnits(includeCatalog: false)
            refreshUnavailablePatchInstruments()
            message = "Blocked instruments may load again. Retry audio or select a sound."
            return true
        } catch { return reportPluginRecoveryError(error) }
    }
    private func reportPluginRecoveryError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == "StageKeysPluginRecovery", ns.code == 3 || ns.code == 4 {
            pluginRecoveryStatus = ns.localizedDescription
        } else {
            pluginRecoveryStatus = "Could not save permission to retry. Existing blocks have not been cleared. Restore app storage access, then restart StageKeys."
        }
        message = pluginRecoveryStatus
        return false
    }
    var audioIsStarting: Bool { audioStartup.isStarting }
    var audioOperationInProgress: Bool { audioIsStarting || patchLoading }
    var audioFailed: Bool { audioStartup.isFailed }
    var audioFailureMessage: String? {
        if audioStartup.failure?.kind == .graphRecoveryRequired, let failure = audio.lastChangeFailure,
           failure.errorDomain == ExternalInstrumentRack.loadCapacityErrorDomain {
            return AudioChangeFailure(diagnostic: failure).localizedDescription
        }
        return audioStartup.failure?.message
    }
    var audioStatusText: String {
        if patchLoading { return "Loading patch…" }
        switch audioStartup {
        case .stopped: return "Stopped"
        case .starting(let attempt): return "Starting (attempt \(attempt) of \(audioRetryPolicy.maximumAttempts))…"
        case .retrying(let attempt, let delay, _): return "Starting (attempt \(attempt) of \(audioRetryPolicy.maximumAttempts), retrying in \(String(format: "%.2f", delay)) s)…"
        case .running: return "Running"
        case .failed: return "Failed"
        }
    }
    @Published private(set) var audioCheckRecording=false
    @Published var masterLimiterBypassed=false {didSet{audio.bypassMasterLimiter(masterLimiterBypassed)}}
    func startAudioCheck() {
        do {
            let folder=saveURL.deletingLastPathComponent().appendingPathComponent("Audio Checks",isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let url=folder.appendingPathComponent("StageKeys-"+UUID().uuidString+".wav")
            try audio.startAudioCheck(at:url) { [weak self] result in
                self?.audioCheckRecording=false
                switch result {
                case .success(let summary):self?.message=String(format:"Audio check saved (%.1f seconds):\n%@",Double(summary.frames)/summary.sampleRate,summary.url.path)
                case .failure(let error):self?.message="Audio check failed: "+error.localizedDescription
                }
            }
            audioCheckRecording=true
        }catch{message=error.localizedDescription}
    }
    func stopAudioCheck(){audio.stopAudioCheck()}
    func copySupportDiagnostics() {
        do {
            let report = SupportDiagnostics(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
                build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
                running: audio.running, status: audioStatus, latency: try? audio.latencyChain(),
                midiSources: midiSources.filter(\.connected).count, loadedSlots: patch.layers.filter(\.loaded).count,
                limiterBypassed: masterLimiterBypassed, recording: audioCheckRecording,
                lastAudioChangeFailure: audio.lastChangeFailure,
                usableOutputPairs: usableOutputPairCount,
                samplerTeardown: audio.samplerTeardownEvidence)
            let text = try report.json()
            #if os(macOS)
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
            message = "Diagnostics copied locally. Review before sharing. No device names, file paths, samples, setlists or plug-in state are included. Underruns and physical keyboard latency are not measured."
        } catch { message = "Could not create diagnostics: \(error.localizedDescription)" }
    }
    @Published var deviceCount = 0
    @Published var midiSources: [MIDIInputSource] = []
    @Published var midiDevices: [MIDIKnownDevice] = []
    @Published var midiStatus = "Looking for MIDI keyboards…"
    private struct HardwareNote: Hashable { var source: Int32; var channel: Int; var note: Int }
    private struct PedalSource: Hashable { var source: Int32; var channel: Int }
    private var hardwareNotes: [HardwareNote: Int] = [:]
    private var nextHardwareKey = 1024
    private var pedalSources: Set<PedalSource> = []
    private struct CCKey: Hashable { var source:Int32; var channel:Int; var cc:Int }
    private var mappedPedals: Set<CCKey> = []
    private var pressedCCs: [CCKey:Bool] = [:]
    private var screenSustain = false
    @Published var held: Set<Int> = []
    @Published var sustain = false
    /// Last accepted wheel position, -1...1. Zero means centred.
    @Published var pitchBend: Float = 0
    private var pitchBendSource:Int32?
    @Published var tonic: Int?
    @Published var tonicLastRoot=0
    @Published var tonicTimbre = 0 {
        didSet {
            if oldValue != tonicTimbre, started, let root = tonic { playTonicNotes(root) }
        }
    }
    @Published var tonicSound:ExternalSound? {didSet{if oldValue != tonicSound {refreshTonicSourceNames();restartTonic()}}}
    @Published var tonicVelocitySelector=false
    @Published private(set) var tonicSoundLoading=false
    private var tonicLoadGeneration=UUID()
    var tonicLocked:Bool {patch.tonicState != nil}
    func toggleTonicPatchLock() {
        if tonicLocked {setlist.patches[selected].tonicState=nil}
        else {setlist.patches[selected].tonicState=TonicPatchState(enabled:tonic != nil,root:tonicLastRoot,timbre:tonicTimbre,sound:tonicSound,velocitySelector:tonicVelocitySelector,gain:tonicGain,brightness:tonicBrightness,shimmer:tonicShimmer,voicing:tonicVoicing)}
        save()
    }
    private func recallTonicPatch() {
        guard let state=patch.tonicState,state.valid else{return}
        tonicVoicing = state.voicing ?? .defaultVoicing
        tonicVelocitySelector=state.velocitySelector;tonicTimbre=state.timbre;tonicSound=state.sound
        tonicGain=state.gain;tonicBrightness=state.brightness;tonicShimmer=state.shimmer
        tonicLastRoot=state.root
        if state.enabled && tonicSound != nil {
            if tonic != state.root { tonic = state.root; playTonicNotes(state.root) }
        } else if tonic != nil { stopTonicNotes(); tonic = nil }
    }
    @Published var tonicCrossover:Float=4
    @Published var tonicVoicing: TonicVoicing = .defaultVoicing {
        didSet {
            if oldValue != tonicVoicing, started, let root = tonic { playTonicNotes(root) }
        }
    }
    private var tonicSampleLayers:[Int]=[]
    private var tonicSourceNames:[String]=[]
    private func refreshTonicSourceNames() {
        tonicSourceNames=[];tonicSampleLayers=[]
        guard let sound=tonicSound,let library=audio.externalRack?.libraryURL,
              let map=try? StageKeysSampler.map(sound,library:library),StageKeysSampler.tonicVelocitySelector(map) != nil else{return}
        tonicSampleLayers=Array(0..<map.layerCount)
        guard StageKeysSampler.tonicVelocitySelector(map)==true else{return}
        tonicSourceNames=map.zones.sorted{$0.velocityLow<$1.velocityLow}.map{ImportedSoundNames.file($0.sample) ?? "Velocity \($0.velocityLow)"}
    }
    var tonicNames:[String] {tonicVelocitySelector ? (tonicSourceNames.count==12 ? tonicSourceNames:(1...12).map{"Velocity \($0)"}):[tonicSound?.name ?? "Choose Sound"]}
    var tonicLabel:String {
        guard tonicSound != nil else{return "Choose Sound"}
        let index=min(max(0,tonicTimbre),tonicNames.count-1)
        return "\(index+1). "+tonicNames[index]
    }
    @Published var tonicGain: Float = 0.32 { didSet { audio.gain(15, tonicGain) } }
    @Published var master: Float = 0.7 { didSet { audio.master(master) } }
    @Published var reverb: Float = 22 { didSet { audio.space(reverb) } }
    @Published var sharedHallReturn:Float = 1 {didSet{audio.sharedHallLevel(sharedHallReturn)}}
    @Published var transition: Float = 1.5
    @Published var activeSnapshot: UUID?
    /// One-step undo for the last destructive snapshot edit. It is bound to the
    /// patch that recorded it, so a later patch change can never restore another
    /// patch's snapshot into the current one.
    struct SnapshotUndo { var patchID: UUID; var action: String; var index: Int; var snapshot: Snapshot }
    @Published var snapshotUndo: SnapshotUndo?
    @Published var learning: Int?
    @Published var learningTarget: MIDIControlTarget?
    @Published var midiActivity = false
    @Published var notesMode = false
    @Published var patchLock = false
    @Published var editRanges = false
    @Published var showRanges = true
    @Published var dynamicMIDIRanges = false
    @Published var showSoundMeters = false { didSet { audio.setSoundMetering(showSoundMeters) } }
    func soundMeter(_ index: Int) -> OutputMeter.Reading? { audio.soundMeter(index) }
    @Published var keyboardPlayable = true {
        didSet { if !keyboardPlayable { releaseScreenNotes() } }
    }
    @Published var showPlayedNotes = true
    @Published var keyboardBase = 48
    @Published var metronome = false { didSet { applyMetronome() } }
    @Published var metronomeSettings = MetronomeSettings() { didSet { applyMetronome() } }
    private func applyMetronome() {
        if !metronomeSettings.followsMIDIClock {
            let wasTracking = midiClockRunning || clockTempo != nil
            resetMIDIClockTracking()
            if wasTracking { audio.clock(performedTempo, metronome); midiFX.updateTempo(performedTempo) }
        }
        audio.metronome(metronome, settings: metronomeSettings)
    }
    /// Play the persisted count-in. When the click is off it stops by itself;
    /// when it is already on the normal click continues in phase.
    func countIn() {
        guard metronomeSettings.countInBars > 0 else { return }
        guard !metronomeSettings.followsMIDIClock else {
            message = "Count In uses the internal clock. Turn off external MIDI clock sync to use it."
            return
        }
        if !started { startIfStopped() }
        guard started && audio.running else {
            // A failed start already published its own actionable failure. Do
            // not replace that with the generic count-in message.
            if !audioFailed { message = "Count In needs audio to be running. Start audio or choose an available output, then try again." }
            return
        }
        audio.countIn(bars: metronomeSettings.countInBars)
    }
    @Published var midiChannel = -1 { didSet { if oldValue != midiChannel { panic() } } }
    @Published var primarySourceID: Int32 = -1 { didSet { if oldValue != primarySourceID { releaseUnselectedMIDIClock(); panic() } } }
    @Published var secondarySourceID: Int32 = -2 { didSet { if oldValue != secondarySourceID { releaseUnselectedMIDIClock(); panic() } } }
    @Published var secondaryChannel = -1 { didSet { if oldValue != secondaryChannel { panic() } } }
    @Published var velocityMinimum = 0
    @Published var velocityMaximum = 127
    @Published var midiSourceNames: [Int32:String] = [:]
    @Published var midiLog: [String] = []
    /// Current MIDI outputs, refreshed when Core MIDI reports a setup change.
    @Published var midiDestinations: [ExternalMIDIDestination] = []
    @Published var disableSilent = false
    @Published var tonicBrightness: Float = 0.7 { didSet { configureTonic() } }
    @Published var tonicShimmer: Float = 0 { didSet { updateShimmer() } }
    @Published var modWheel: Float = 1 { didSet { updateToneFilters() } }
    private func updateToneFilters() {
        for i in patch.layers.indices {
            let l = playbackLayer(i); guard l.loaded else { continue }
            audio.filter(i, l, mod: modWheel)
            audio.modulation(i, value: modWheel)
            if let destination = l.midiDestinationID { sendMIDI(destination, 0xb0 | UInt8(l.midiOutputChannel), 1, UInt8((max(0, min(1, modWheel)) * 127).rounded())) }
            for (slot, fx) in l.effects.enumerated() where fx.kind == 1 && fx.enabled && fx.parameters == nil { audio.effect(i, slot, 1, fx.amount * (0.2 + 0.8 * modWheel)) }
        }
    }
    private func updateShimmer() {configureTonic()}
    private func configureTonic() {
        var layer=Layer(name:"Tonic Pad",instrument:-1,gain:tonicGain)
        layer.external=tonicSound
        if !tonicSampleLayers.isEmpty {
            let banks=(0..<ExternalInstrumentRack.tonicBankCount).map{ImportedBranch(name:"Tonic bank \($0+1)",sampleLayers:tonicSampleLayers,rack:ImportedRack(effects:[]))}
            layer.importedRack=ImportedRack(branches:banks,effects:[])
        }
        var tone=AudioEffect();tone.kind=1;tone.parameters=[200*pow(100,max(0,min(1,tonicBrightness))),0.707,1]
        var shimmer=AudioEffect();shimmer.kind=10
        var values=AudioEffectCatalog.defaults(for:10);values[0]=1;values[7]=1;values[8]=max(0,min(1,tonicShimmer))*0.5;shimmer.parameters=values;shimmer.enabled=tonicShimmer>0
        layer.effects=[tone,shimmer,AudioEffect()]
        audio.configure(15,layer);audio.gain(15,tonicGain)
    }
    private func stopTonicNotes() {
        audio.externalRack?.stopTonic(seconds: Double(tonicCrossover))
    }
    private func playTonicNotes(_ root: Int) {
        configureTonic()
        guard tonicSound != nil else { return }
        // Legacy timbre maps reserve MIDI velocities 1–12 as selectors.
        // Ordinary samplers use the reference trigger for Root Only.
        let velocity: Float
        if tonicVelocitySelector {
            velocity = Float(tonicTimbre + 1) / 127
        } else {
            velocity = tonicVoicing == .rootOnly ? 1 : 0.65
        }
        audio.externalRack?.crossfadeTonic(root: root, velocity: velocity,
            seconds: Double(tonicCrossover), voicing: tonicVoicing)
    }
    private func restartTonic() {
        guard started else{return}
        let root=tonic
        audio.panic(channel:15);configureTonic()
        if let root {playTonicNotes(root)}
    }
    func selectTonicRoot(_ root:Int) {
        guard (0..<12).contains(root),started else{return}
        tonicLastRoot=root
        guard tonic != nil,tonic != root else{return}
        tonic=root;playTonicNotes(root)
    }
    /// Validate a library preset before selection without copying its assets.
    /// Only the already-supported looped-note map and twelve-timbre selector are
    /// safe on the Tonic Pad; Audio Units are intentionally excluded.
    private func tonicEligibility(_ sound:ExternalSound)throws->Bool {
        guard sound.kind == .samplerPreset,let root=audio.externalRack?.libraryURL else {throw ExternalInstrumentError.unsupportedFormat}
        let map=try StageKeysSampler.map(sound,library:root)
        if let name=sound.fileName {_ = try SamplerEnvelopeEdit.tonicPlayback(SamplerEnvelopeEdit.document(root.appendingPathComponent(name)))}
        guard let velocitySelector=StageKeysSampler.tonicVelocitySelector(map) else {
            throw MainStagePatch.Failure.invalid("This pad has an unsupported key/velocity selector. Choose a looped instrument covering MIDI 36–47 at normal velocity, or the supported twelve-timbre sampler.")
        }
        return velocitySelector
    }
    private func loadTonicSound(_ sound:ExternalSound,persist:Bool=true,completion:@escaping(Result<Void,Error>)->Void) {
        guard let rack=audio.externalRack else {tonicSoundLoading=false;completion(.failure(ExternalInstrumentError.missingFile));return}
        let channel=15,previous=tonicSound,wasEnabled=tonic != nil,oldRoot=tonic,previousVelocitySelector=tonicVelocitySelector,previousTimbre=tonicTimbre
        let generation=UUID();tonicLoadGeneration=generation
        tonicSoundLoading=true
        do {
            let velocitySelector=try tonicEligibility(sound)
            rack.load(sound,channel:channel){ [weak self] result in
                guard let self,self.tonicLoadGeneration==generation else{return}
                switch result {
                case .success:
                    self.audio.adoptExternalSound(sound,channel:channel)
                    self.tonicVelocitySelector=velocitySelector;self.tonicTimbre=0;self.tonicSound=sound
                    if wasEnabled,let oldRoot {self.tonic=oldRoot;self.playTonicNotes(oldRoot)}
                    self.tonicSoundLoading=false;if persist {self.save()};completion(.success(()))
                case .failure(let error):
                    let failure = self.audio.recordInstrumentLoadFailure(error, channel: channel)
                    if failure.diagnostic.lastGraphFailure?.wasRunning == true && !self.audio.running {
                        // Do not recursively mutate the stopped graph or erase
                        // the previous pad selection while recovery is required.
                        self.tonicSoundLoading = false; self.message = failure.localizedDescription
                        completion(.failure(failure)); return
                    }
                    if let previous {
                        rack.load(previous,channel:channel){ [weak self] restore in
                            guard let self,self.tonicLoadGeneration==generation else{return}
                            switch restore {
                            case .success:
                                self.audio.adoptExternalSound(previous,channel:channel)
                                self.tonicVelocitySelector=previousVelocitySelector;self.tonicTimbre=previousTimbre
                                if wasEnabled,let oldRoot {self.tonic=oldRoot;self.playTonicNotes(oldRoot)}
                                self.message=error.localizedDescription
                            case .failure(let restoreError):
                                let restoreFailure = self.audio.recordInstrumentLoadFailure(restoreError, channel: channel)
                                if restoreFailure.diagnostic.lastGraphFailure?.wasRunning == true && !self.audio.running {
                                    self.tonicSoundLoading = false; self.message = restoreFailure.localizedDescription
                                    completion(.failure(restoreFailure)); return
                                }
                                self.audio.adoptExternalSound(nil,channel:channel)
                                self.tonicVelocitySelector=previousVelocitySelector;self.tonicTimbre=previousTimbre
                                self.tonicSound=nil;self.tonic=nil
                                self.message="Could not restore the previous Tonic Pad sound: "+restoreError.localizedDescription
                            }
                            self.tonicSoundLoading=false
                            completion(.failure(error))
                        }
                    } else {self.audio.adoptExternalSound(nil,channel:channel);self.tonicSound=nil;self.tonic=nil;self.tonicVelocitySelector=false;self.tonicTimbre=0;self.message=error.localizedDescription;self.tonicSoundLoading=false;completion(.failure(error))}
                }
            }
        }catch {tonicSoundLoading=false;message=error.localizedDescription;completion(.failure(error))}
    }
    func setTonicInstrument(_ sound:ExternalSound) {
        loadTonicSound(sound){_ in}
    }
    /// Preview a validated library sound without committing it to session storage.
    /// The picker restores its captured baseline on Cancel.
    func auditionTonicInstrument(_ sound:ExternalSound) {
        loadTonicSound(sound,persist:false){_ in}
    }
    func restoreTonicInstrument(_ sound:ExternalSound?,velocitySelector:Bool,timbre:Int) {
        tonicLoadGeneration=UUID();tonicSoundLoading=false
        guard let sound else {resetTonicSound(persist:false);return}
        loadTonicSound(sound,persist:false){[weak self] result in
            guard case .success = result,let self else{return}
            self.tonicVelocitySelector=velocitySelector
            self.tonicTimbre=min(max(0,timbre),self.tonicNames.count-1)
        }
    }
    func commitTonicInstrumentSelection(){save()}
    func tonicSoundEligibility(_ sound:ExternalSound)->String? {
        do {_ = try tonicEligibility(sound);return nil}
        catch {return error.localizedDescription}
    }
    func importTonicInstrument(_ url:URL,samples:URL) {
        guard ["exs","aupreset"].contains(url.pathExtension.lowercased()) else{message="Choose a sampler instrument (.aupreset or .exs).";return}
        guard let sound=importLibrarySound(url,sampleRoot:samples) else{return}
        guard let eligibility=tonicSoundEligibility(sound) else { setTonicInstrument(sound);return }
        message=eligibility
    }
    private func resetTonicSound(persist:Bool){tonic=nil;audio.panic(channel:15);tonicVelocitySelector=false;tonicTimbre=0;tonicSound=nil;if persist{save()}}
    func clearTonicSound(){resetTonicSound(persist:true)}
    let midiFX = MIDIFXProcessor()
    private var midiOutput: ExternalMIDIOutput?
    private var outputNotes: [Int: [Int: Int]] = [:]
    /// Tempo shared by every patch whose tempo is not locked to the patch.
    @Published var liveTempo: Double = 72
    /// Last tempo measured from external MIDI Clock. Nil when clock sync is
    /// off or stopped, so the patch/live tempo policy resumes immediately.
    @Published private(set) var clockTempo: Double?
    private var midiClockTempo = MIDIClockTempo()
    /// Which timing the current tempo window is built from. Mixing packet stamps with
    /// receipt times inside one 24-pulse window reports a tempo that never happened.
    private var midiClockPacketTiming: Bool?
    private var midiClockRunning = false
    private var midiClockSource: Int32?
    /// Drop every piece of external-clock state so the stored patch/live tempo
    /// is authoritative again. The caller reapplies `performedTempo` when audio
    /// needs to leave clock sync immediately.
    private func resetMIDIClockTracking() {
        midiClockRunning = false
        midiClockSource = nil
        midiClockTempo.reset()
        clockTempo = nil
    }

    private func stopFollowingMIDIClock() {
        guard midiClockRunning else { return }
        audio.midiClockStop()
        resetMIDIClockTracking()
        audio.clock(performedTempo, metronome)
        midiFX.updateTempo(performedTempo)
    }

    private func releaseUnselectedMIDIClock() {
        if let source = midiClockSource, !acceptsMIDIClock(source: source) {
            stopFollowingMIDIClock()
        }
    }

    /// The tempo actually being performed: a locked patch plays its own tempo,
    /// an unlocked patch keeps the live tempo across patch switches, and an
    /// active external clock supersedes both while it is running.
    var performedTempo: Double {
        if metronomeSettings.followsMIDIClock, let clockTempo { return clockTempo }
        return PatchTransposition.resolvedTempo(locked: patch.tempoLocked, patchTempo: patch.tempo, liveTempo: liveTempo)
    }
    private var lastTaps: [Date] = []
    private struct Audition {
        let token: UUID
        let patchID: UUID
        let layerID: UUID
        let index: Int
        let pluginUnit: AVAudioUnit?
        /// Updated when the instrument interface closes so its edits survive the
        /// audition teardown instead of reverting to the state captured on open.
        var pluginState: Data?
        var retainPluginState = false
        var draft: Layer
        var isolatedLibrary = false
        var sharedGraphChanged=false
    }
    private var audition: Audition?
    func saveEffectPreset(_ effect:AudioEffect,name:String) {
        var saved=effect
        if effect.usesCreamCoat {saved.reverbCore="creamcoat"}
        let preset=EffectPreset(name:name.trimmingCharacters(in:.whitespacesAndNewlines),effect:saved)
        guard preset.validate(),effectPresets.count<128 else{message="Enter a preset name of 1–80 characters. Up to 128 presets can be saved.";return}
        let updated=effectPresets+[preset]
        do {try EffectPresetArchive.save(updated,to:saveURL.deletingLastPathComponent().appendingPathComponent("effect-presets.json"));effectPresets=updated}
        catch {message="Could not save effect preset: \(error.localizedDescription)"}
    }
    func playbackLayer(_ index: Int) -> Layer {
        if let audition, audition.patchID == patch.id, audition.index == index, patch.layers[index].id == audition.layerID { return audition.draft }
        return patch.layers[index]
    }
    @discardableResult
    func beginAudition(_ index: Int) -> UUID? {
        pendingLayerCommits.removeAll()
        cancelAudition()
        guard patch.layers.indices.contains(index) else { return nil }
        cancelTransition()
        let layer = patch.layers[index], token = UUID()
        let state = try? audio.pluginStateData(channel:index,sound:layer.external)
        let pluginUnit = layer.external?.kind == .audioUnit ? audio.loadedUnit(channel:index,sound:layer.external) : nil
        audition = Audition(token:token,patchID:patch.id,layerID:layer.id,index:index,pluginUnit:pluginUnit,pluginState:state ?? nil,draft:layer)
        return token
    }
    func previewLayer(_ index: Int, _ proposed: Layer, token: UUID) {
        guard let session = audition, session.token == token, session.patchID == patch.id, session.index == index,
              patch.layers.indices.contains(index), patch.layers[index].id == session.layerID else { return }
        var layer = proposed; layer.gain = session.isolatedLibrary ? 0.6:patch.layers[index].gain; layer.muted = session.isolatedLibrary ? false:patch.layers[index].muted
        var validation = Setlist(); validation.patches = [Patch(name:"Audition",layers:[layer],snapshots:[])]
        guard (try? validation.validate()) != nil else { return }
        // Reject known unavailable resources before changing note ownership or the draft.
        do { try audio.prepareSoundChange(index, layer, revalidateResources: true) }
        catch { message = error.localizedDescription; return }
        let previous = session.draft
        if requiresNoteReset(from: previous, to: layer) {
            midiFX.panic(channel:index); audio.panic(channel:index)
        }
        audition?.draft = layer
        configureMIDI(index,layer); audio.audition(index,layer)
        audio.gain(index,layer.loaded && !layer.muted ? layer.gain : 0)
        updateToneFilters(); applySustain()
    }
    private func requiresNoteReset(from previous: Layer, to proposed: Layer) -> Bool {
        previous.instrument != proposed.instrument || previous.external != proposed.external ||
        previous.pluginState != proposed.pluginState ||
        previous.samplerAttackMinimum != proposed.samplerAttackMinimum ||
        previous.samplerEnvelope != proposed.samplerEnvelope ||
        previous.importedRack?.audioTopology != proposed.importedRack?.audioTopology ||
        previous.midiDestinationID != proposed.midiDestinationID ||
        previous.effectiveTranspose != proposed.effectiveTranspose ||
        previous.low != proposed.low || previous.high != proposed.high ||
        previous.midiOutputChannel != proposed.midiOutputChannel ||
        previous.blockSustain != proposed.blockSustain ||
        previous.octaveEffect != proposed.octaveEffect ||
        previous.midiEffectEnabled != proposed.midiEffectEnabled ||
        previous.midiProgram != proposed.midiProgram
    }
    func endAudition(_ token: UUID?, confirmedUnit: AVAudioUnit? = nil) {
        guard let session = audition, token == session.token else { return }
        guard session.patchID == patch.id, patch.layers.indices.contains(session.index), patch.layers[session.index].id == session.layerID else { audition=nil; return }
        let current=patch.layers[session.index]
        let resetNeeded=requiresNoteReset(from:session.draft,to:current)
        if resetNeeded && !session.retainPluginState {
            midiFX.panic(channel:session.index); audio.panic(channel:session.index)
        }
        audition=nil
        if session.retainPluginState {
            let unit = confirmedUnit ?? session.pluginUnit
            if let unit, audio.adoptPluginState(channel:session.index,sound:current.external,unit:unit,state:session.pluginState) {
                setlist.patches[selected].layers[session.index].pluginState=session.pluginState
            }
        } else if !resetNeeded {
            // A settings-only audition never reloaded the voice. Keep the
            // installed unit and cache the document's state for the following
            // configure; restoring here would panic the notes it preserved.
            if let unit=session.pluginUnit {
                audio.adoptPluginState(channel:session.index,sound:current.external,unit:unit,state:current.pluginState)
            }
        } else if let state=session.pluginState {
            let keptCurrentState: Bool
            if let unit=session.pluginUnit {
                do {
                    keptCurrentState=try audio.preservePluginStateIfUnchanged(
                        channel:session.index,sound:current.external,unit:unit,state:state)
                } catch { keptCurrentState=false }
            } else { keptCurrentState=false }
            if keptCurrentState {
                setlist.patches[selected].layers[session.index].pluginState=state
            } else {
                do { try audio.restoreAuditionState(session.index,state); setlist.patches[selected].layers[session.index].pluginState=state }
                catch { message=audio.lastChangeFailure.map { AudioChangeFailure(diagnostic:$0).localizedDescription } ?? error.localizedDescription }
            }
        }
        synchronizeSolo()
        let original=patch.layers[session.index]
        if session.sharedGraphChanged {
            do {try audio.configureSharedProcessingGraph(patch.effectiveSharedProcessing,layers:patch.layers)}
            catch {audio.rejectPatchChange(error);message=error.localizedDescription;return}
        }
        configureMIDI(session.index,original); audio.configure(session.index,original)
        audio.gain(session.index,original.loaded && !original.muted ? original.gain : 0)
        if session.isolatedLibrary {for (i,layer) in patch.layers.enumerated() where i != session.index {audio.gain(i,layer.loaded && !layer.muted ? layer.gain:0)};audio.gain(15,tonicGain)}
        updateToneFilters(); applySustain()
    }
    @discardableResult func auditionLibrarySound(_ index:Int,_ layer:Layer,sharedProcessing:SharedProcessingGraphPlan? = nil)->UUID? {
        guard started && audio.running else { message = "Start audio before auditioning a sound."; return nil }
        guard !patchLoading else { message = "Wait for the patch to finish loading before auditioning a sound."; return nil }
        guard patch.layers.indices.contains(index) else { return nil }
        var validation = Setlist(); validation.patches = [Patch(name:"Audition",layers:[layer],snapshots:[])]
        guard (try? validation.validate()) != nil else { message = "The sound contains unsupported or invalid settings."; return nil }
        do { try audio.prepareSoundChange(index, layer, revalidateResources: true) }
        catch { message = error.localizedDescription; return nil }
        guard sharedProcessing.map({$0.valid(layers:[layer])}) ?? true else{message="This sound has invalid shared processing dependencies.";return nil}
        let previewGraph=SharedProcessingGraphPlan.loadingPreset(sharedProcessing,for:patch.layers[index].id,into:patch.effectiveSharedProcessing)
        var preview=layer;preview.id=patch.layers[index].id
        var candidate=patch;candidate.layers[index]=preview;candidate.sharedProcessing=nil;candidate.sharedProcessingGraph=previewGraph
        var check=Setlist();check.patches=[candidate]
        guard (try? check.validate()) != nil else{message="This audition exceeds the shared processing limits.";return nil}
        guard let token=beginAudition(index) else{return nil}
        audition?.sharedGraphChanged=true
        do {try audio.configureSharedProcessingGraph(previewGraph,layers:candidate.layers)}
        catch {message=error.localizedDescription;endAudition(token);return nil}
        panic();audition?.isolatedLibrary=true
        for i in patch.layers.indices where i != index {audio.gain(i,0)}
        audio.gain(15,0);audio.gain(index,0,seconds:0);audio.setSoloChannels([]);previewLayer(index,preview,token:token)
        return token
    }
    func cancelAudition() { endAudition(audition?.token) }
    func confirmAudition(_ token: UUID?, index: Int, layer: Layer) {
        guard let session=audition, session.token == token, session.patchID == patch.id, session.index == index, patch.layers.indices.contains(index), patch.layers[index].id == session.layerID else { return }
        var final=layer; final.gain=patch.layers[index].gain; final.muted=patch.layers[index].muted
        let confirmedUnit = layer.external?.kind == .audioUnit ? audio.loadedUnit(channel:index,sound:layer.external) : nil
        if layer.external?.kind == .audioUnit {
            guard confirmedUnit != nil else {message="Wait for the selected instrument to finish loading before confirming its settings.";return}
            do { if let state=try audio.pluginStateData(channel:index,sound:layer.external) { final.pluginState=state } }
            catch { message=error.localizedDescription; return }
        }
        if requiresNoteReset(from: session.draft, to: layer) {
            midiFX.panic(channel:index); audio.panic(channel:index)
        }
        // Keep the confirmed state on the installed voice. The discard path
        // restores the old state and replaces the unit, which panics held notes.
        audition?.retainPluginState=true
        audition?.pluginState=final.pluginState
        endAudition(token, confirmedUnit: confirmedUnit)
        commitLayer(index,final,preserveHeldNotes:true)
    }
    private var snapshotTimer: Timer?
    private var snapshotTransitionGeneration = UUID()
    private var midiEffectSaveWork: DispatchWorkItem?
    private var notifications: [NSObjectProtocol] = []
    let audio = AudioController()
    let midi = MIDIInput()
    @Published var librarySounds: [LibrarySound] = []
    /// Managed-content problems per library sound id. Detection runs when the
    /// library is opened or changed, so browsing never touches the disk per row.
    @Published private(set) var libraryContentIssues:[String:LibraryContentIssue] = [:]
    @Published var gainMatchTargetDB:Double = -24
    @Published var gainMatchReferenceName:String?
    @Published private(set) var soundRatings:[String:Int]=[:]
    /// Personal favorites keyed by rating id, persisted next to the ratings.
    @Published private(set) var soundFavorites:[String:Bool]=[:]
    @Published var libraryRangePreview: Layer?
    private var libraryRangePreviewIndex: Int?
    var displayedLayers:[Layer] {
        var layers=patch.layers
        if let index=libraryRangePreviewIndex,layers.indices.contains(index),var preview=libraryRangePreview {preview.id=layers[index].id;layers[index]=preview}
        return layers
    }
    func displayedLayerRange(_ index: Int) -> ClosedRange<Int>? {
        guard patch.layers.indices.contains(index) else { return nil }
        if dynamicMIDIRanges {
            guard started, !patchLoading else { return nil }
            if let audition, audition.isolatedLibrary, audition.index != index { return nil }
            return midiFX.activeOutputRange(channel: index, transpose: patch.transpose)
        }
        let layer = displayedLayers[index]
        return layer.low...layer.high
    }
    func rateSound(_ id:String,_ value:Int) {
        guard let updated=SoundRatingArchive.setting(value,for:id,in:soundRatings) else{return}
        do {try SoundRatingArchive.save(updated,to:saveURL.deletingLastPathComponent().appendingPathComponent("sound-ratings.json"));soundRatings=updated}
        catch {message="Could not save sound rating: \(error.localizedDescription)"}
    }
    func toggleFavorite(_ id:String) {
        guard let updated=SoundFavoriteArchive.toggling(id,in:soundFavorites) else{return}
        do {try SoundFavoriteArchive.save(updated,to:saveURL.deletingLastPathComponent().appendingPathComponent("sound-favorites.json"));soundFavorites=updated}
        catch {message="Could not save sound favorite: \(error.localizedDescription)"}
    }
    func setSoundRecommended(_ id:String,_ value:Bool) {
        guard let index=librarySounds.firstIndex(where:{$0.id==id}) else{return}
        var updated=librarySounds;var tags=updated[index].tags ?? BrowserSound.library(updated[index]).tags
        tags.recommended=value;updated[index].tags=tags
        do {try SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json")).write(updated);librarySounds=updated}
        catch {message="Could not save recommendation: \(error.localizedDescription)"}
    }
    func setSoundComplexity(_ id:String,_ value:String?) {
        guard value.map({["Simple","Moderate","Complex"].contains($0)}) ?? true,let index=librarySounds.firstIndex(where:{$0.id==id}) else{return}
        var updated=librarySounds;var tags=updated[index].tags ?? BrowserSound.library(updated[index]).tags
        tags.complexity=value;tags.markAuthored(.complexity);updated[index].tags=tags
        do {try SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json")).write(updated);librarySounds=updated}
        catch {message="Could not save sound tags: \(error.localizedDescription)"}
    }
    func setSoundNoteRanges(_ id:String,_ values:[String]) {
        guard values.count<=4,Set(values).count==values.count,values.allSatisfy({LibraryNoteRange(rawValue:$0) != nil}),let index=librarySounds.firstIndex(where:{$0.id==id}) else{return}
        var updated=librarySounds;var tags=updated[index].tags ?? BrowserSound.library(updated[index]).tags
        tags.noteRanges=LibraryNoteRange.allCases.map(\.rawValue).filter{values.contains($0)}
        tags.markAuthored(.noteRange)
        updated[index].tags=tags
        do {try SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json")).write(updated);librarySounds=updated}
        catch {message="Could not save Note Range tags: \(error.localizedDescription)"}
    }
    func previewLibraryRange(_ index:Int,_ layer:Layer?) {libraryRangePreviewIndex=layer == nil ? nil:index;libraryRangePreview=layer}
    struct ConcertPreview {let id=UUID();let source:URL;let inventory:MainStageConcert.Inventory}
    @Published private(set) var mainStageConcertPreview:ConcertPreview?
    @Published var mainStageImportReport:MainStagePatch.Report?
    @Published private(set) var mainStageDeconstruction:PerformanceDeconstruction.Plan?
    @Published private(set) var abletonDeconstruction:PerformanceDeconstruction.Plan?
    private var abletonReviewedEntries:[LibrarySound]=[]
    @Published private(set) var abletonPackPreview:AbletonPack.Draft?
    @Published private(set) var nordProgramPreview:NordProgram.Preview?
    @Published private(set) var nordProgramReplacements:[String:String]=[:]
    @Published private(set) var nordProgramEffects:[String:Set<String>]=[:]
    @Published var mainStageChannelSelection:Set<Int>?
    @Published var mainStageOutcomes:[MainStageChannelOutcome]=[]
    @Published var mainStageSearches:[MainStageDiscovery.Search]=[]
    @Published var mainStageEffectSelections:[Int:MainStageProcessing.Selection]=[:]
    private var mainStageDiscoveryCandidates:[String:[MainStageDiscovery.Candidate]]?
    private struct MainStageAuthorizedFolder:Codable,Equatable {
        var bookmark:Data
        var label:String
    }
    private var mainStageAuthorizedFolders:[MainStageAuthorizedFolder]=[]
    private var mainStageAuthorizedFoldersURL:URL {saveURL.deletingLastPathComponent().appendingPathComponent("mainstage-authorized-folders.json")}
    private var mainStageBookmarkCreationOptions:URL.BookmarkCreationOptions {
        #if os(macOS)
        return .withSecurityScope
        #else
        return []
        #endif
    }
    private var mainStageBookmarkResolutionOptions:URL.BookmarkResolutionOptions {
        #if os(macOS)
        return .withSecurityScope
        #else
        return []
        #endif
    }
    func rememberMainStageSampleFolder(_ url:URL) {
        do {
            let bookmark=try url.bookmarkData(options:mainStageBookmarkCreationOptions,includingResourceValuesForKeys:[.isDirectoryKey],relativeTo:nil)
            var stale=false
            let resolved=try URL(resolvingBookmarkData:bookmark,options:mainStageBookmarkResolutionOptions,relativeTo:nil,bookmarkDataIsStale:&stale)
            guard !stale,(try resolved.resourceValues(forKeys:[.isDirectoryKey])).isDirectory==true else{throw CocoaError(.fileReadNoSuchFile)}
            let candidate=MainStageAuthorizedFolder(bookmark:bookmark,label:url.lastPathComponent)
            mainStageAuthorizedFolders.removeAll{folder in
                var otherStale=false
                return (try? URL(resolvingBookmarkData:folder.bookmark,options:mainStageBookmarkResolutionOptions,relativeTo:nil,bookmarkDataIsStale:&otherStale).standardizedFileURL)==resolved.standardizedFileURL
            }
            mainStageAuthorizedFolders.insert(candidate,at:0)
            mainStageAuthorizedFolders=Array(mainStageAuthorizedFolders.prefix(8))
            let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
            try RecoverableSessionFile.write(encoder.encode(mainStageAuthorizedFolders),to:mainStageAuthorizedFoldersURL,limit:1_000_000) { data in
                let decoded=try JSONDecoder().decode([MainStageAuthorizedFolder].self,from:data)
                guard decoded.count<=8,decoded.allSatisfy({!$0.bookmark.isEmpty && $0.bookmark.count<=128_000 && !$0.label.isEmpty && $0.label.count<=200}) else{throw SetlistError.invalid}
            }
        }catch{message="Could not remember this sample folder: \(error.localizedDescription)"}
    }
    func rememberedMainStageLocations()->[MainStageDiscovery.Location] {
        mainStageAuthorizedFolders.compactMap { folder in
            var stale=false
            guard let url=try? URL(resolvingBookmarkData:folder.bookmark,options:mainStageBookmarkResolutionOptions,relativeTo:nil,bookmarkDataIsStale:&stale),!stale,
                  (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true else{return nil}
            return MainStageDiscovery.Location(instruments:url,samples:url,label:"Remembered · "+folder.label)
        }
    }
    /// Retain and inspect a MainStage source, then discover its dependencies.
    /// UI callers stop after discovery so channel/effect choices can be reviewed;
    /// the default keeps the programmatic one-shot import used by automation and tests.
    func importMainStageAutomatically(_ url:URL,locations:[MainStageDiscovery.Location]?=nil,installedAudioUnits:[ExternalAUIdentity]?=nil,convertAfterDiscovery:Bool=true,createPatch:Bool=false) {
        guard !libraryImportBusy else{return}
        if url.pathExtension.lowercased()=="concert" {inspectMainStageConcert(url,createPatch:createPatch);return}
        importMainStagePatch(url)
        discoverMainStageSources(url,locations:locations,installedAudioUnits:installedAudioUnits,convertAfterDiscovery:convertAfterDiscovery,createPatch:createPatch)
    }
    private func discoverMainStageSources(_ url:URL,locations:[MainStageDiscovery.Location]?=nil,installedAudioUnits:[ExternalAUIdentity]?=nil,convertAfterDiscovery:Bool=false,createPatch:Bool=false) {
        guard !libraryImportBusy,let report=mainStageImportReport,let archive=report.sourceArchiveID else{return}
        let retained=saveURL.deletingLastPathComponent().appendingPathComponent("MainStage Sources/"+archive+"/Source.patch")
        let retainedSamples=report.concertSelection==nil ? retained:retained.appendingPathComponent("Original.concert",isDirectory:true)
        let names=Set(report.channels.flatMap(\.instruments)),searchLocations=locations ?? (MainStageDiscovery.locations(source:url,retained:retainedSamples)+rememberedMainStageLocations())
        libraryImportCancelRequested=false;libraryImportBusy=true
        Task { @MainActor in
            let scopedURLs=Array(Set(searchLocations.flatMap{[$0.instruments,$0.samples]}))
            let scopes=scopedURLs.map{$0.startAccessingSecurityScopedResource()}
            defer{for (url,access) in zip(scopedURLs,scopes) where access {url.stopAccessingSecurityScopedResource()}}
            let discovery=await Task.detached {MainStageDiscovery.find(names,locations:searchLocations)}.value
            mainStageSearches=discovery.searches
            guard !libraryImportCancelRequested else {
                libraryImportBusy=false;libraryImportProgress="Import cancelled. No prepared catalog entries were committed."
                for index in mainStageOutcomes.indices where mainStageOutcomes[index].state == .pending {mainStageOutcomes[index].state = .cancelled}
                return
            }
            mainStageDiscoveryCandidates=discovery.candidates
            libraryImportBusy=false
            if !convertAfterDiscovery {
                for (index,channel) in report.channels.enumerated() where selectedMainStageChannels.contains(index) {
                    if channel.unsupportedInstrumentFamily != nil {
                        mainStageOutcomes[index].state = .unsupported
                        mainStageOutcomes[index].detail = channel.nativeInstrumentStatus
                    } else if channel.instruments.count == 1,let name=channel.instruments.first {
                        let candidates=discovery.candidates[name] ?? []
                        if candidates.isEmpty {
                            mainStageOutcomes[index].state = .needsSamples
                            mainStageOutcomes[index].detail = "Original EXS instrument not found. Choose the folder containing its instrument and samples."
                        } else if Set(candidates.compactMap(\.identity)).count > 1 {
                            mainStageOutcomes[index].state = .needsSamples
                            mainStageOutcomes[index].detail = "Different EXS maps or sample contents share this filename. Choose the intended source folder."
                        } else if candidates.allSatisfy({$0.sampleIssue != nil}) {
                            mainStageOutcomes[index].state = .needsSamples
                            mainStageOutcomes[index].detail = candidates.compactMap(\.sampleIssue).first ?? "The EXS instrument was found, but its original samples are unavailable."
                        } else {
                            mainStageOutcomes[index].state = .pending
                            mainStageOutcomes[index].detail = "EXS instrument located. Review effects, then convert to verify and retain every referenced sample."
                        }
                    } else if channel.instruments.count > 1 {
                        mainStageOutcomes[index].state = .unsupported
                        mainStageOutcomes[index].detail = "Multiple sampler instruments require channel topology translation; none will be silently flattened."
                    } else if !channel.thirdPartyAudioUnits.isEmpty {
                        mainStageOutcomes[index].state = .pending
                        mainStageOutcomes[index].detail = "Saved Audio Unit state is ready for installed-component verification during conversion."
                    }
                }
                let located=mainStageOutcomes.filter{$0.state == .pending}.count
                let missing=mainStageOutcomes.filter{$0.state == .needsSamples}.count
                libraryImportProgress="Preflight complete · \(located) channel(s) ready to verify · \(missing) need original instruments or samples. Review channels and effects before converting. No sounds were added."
                return
            }
            importMainStageSamplers(retainedSamples,installedAudioUnits:installedAudioUnits,allowPartial:true,automaticEffects:createPatch,createPatch:createPatch)
        }
    }
    var selectedMainStageChannels:Set<Int> {
        guard let report=mainStageImportReport else{return []}
        return (mainStageChannelSelection ?? Set(report.channels.indices)).filter{report.channels.indices.contains($0) && report.channels[$0].isConvertible}
    }
    func selectMainStageChannel(_ index:Int,_ enabled:Bool) {
        var selection=selectedMainStageChannels
        if enabled {selection.insert(index)} else {selection.remove(index)}
        mainStageChannelSelection=selection
    }
    func mainStageSelection(_ channel:Int)->MainStageProcessing.Selection {mainStageEffectSelections[channel] ?? .none}
    func setMainStageEffectSelection(_ selection:MainStageProcessing.Selection,for channel:Int)throws {
        guard let report=mainStageImportReport,report.channels.indices.contains(channel) else{throw MainStagePatch.Failure.invalid("Import the MainStage source patch again to choose its effects.")}
        let draft=try mainStageProcessing(channel)
        if let problem=draft.selectionProblem(selection) {throw MainStagePatch.Failure.invalid(problem)}
        mainStageEffectSelections[channel]=selection
    }
    func convertIncludedMainStageSounds() {
        guard let id=mainStageImportReport?.sourceArchiveID,UUID(uuidString:id) != nil else{return}
        let retained=saveURL.deletingLastPathComponent().appendingPathComponent("MainStage Sources/"+id+"/Source.patch",isDirectory:true)
        importMainStageSamplers(mainStageImportReport?.concertSelection==nil ? retained:retained.appendingPathComponent("Original.concert",isDirectory:true),allowPartial:true)
    }
    @Published var libraryImportBusy=false
    private var libraryImportCancelRequested=false
    func cancelLibraryImport(){libraryImportCancelRequested=true;nordImportCancellation?.cancel()}
    @Published var nordImportPreview:NordNative.Preview?
    @Published var nordBundlePreview:NordBundle.Preview?
    private var nordBundleURL:URL?
    private var nordInspecting=false
    private var nordImportBytes:Data?
    private var nordImportCancellation:NordNative.Cancellation?
    #if DEBUG
    var debugNordImportBeforeCommit:(() throws -> Void)?
    var debugAbletonBeforeCommit:(() throws -> Void)?
    #endif
    private func checkLibraryImportCancellation()throws {
        if libraryImportCancelRequested {throw MainStagePatch.Failure.invalid("Import cancelled. No prepared catalog entries were committed.")}
    }
    @Published var libraryImportProgress:String?
    @Published var savedSetlists: [SetlistLibraryDescriptor] = []
    @Published var pendingSetlistShare: SetlistShareImportPlan?
    @Published var setlistLibraryIssues: [SetlistLibraryIssue] = []
    @Published var archivedSetlists: [SetlistTrashEntry] = []
    @Published var currentSetlistID: UUID?
    /// Last-opened order for the setlist browser. Advisory state: the library
    /// documents remain the source of truth, and unknown ids are ignored.
    @Published private(set) var recentSetlistIDs: [UUID] = []
    private let saveURL: URL
    private let audioRetryPolicy = AudioStartupRetryPolicy()
    private var audioStartGeneration = UUID()
    private var audioAttempt = 0
    private var lastAudioOutputName: String?
    private var preferredAudioOutputUID: String?
    private var preferredBufferFrames: UInt32?
    private var restoredAudioOutput = false
    private var restoredAudioBuffer = false
    private var legacyVersion = 1
    private var legacyData: Data?
    @Published private(set) var sessionRecoveryRequired = false
    /// The saved session names a schema newer than this build reads. It stays on
    /// disk untouched, autosaves stay blocked, and recovery must not replace it
    /// with an older copy: the user has to update StageKeys instead.
    @Published private(set) var sessionSavedByNewerVersion = false
    @Published private(set) var settingsRecoveryRequired = false
    @Published private(set) var libraryRecoveryRequired = false
    @Published private(set) var ratingsRecoveryRequired = false
    @Published private(set) var favoritesRecoveryRequired = false
    @Published private(set) var presetsRecoveryRequired = false
    var patch: Patch { setlist.patches[selected] }
    var hasUnavailableLegacyVoices:Bool {patch.layers.contains{$0.instrument>=0 && $0.external==nil && $0.midiDestinationID==nil}}
    init() {
        let base = ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("StageKeys")
        saveURL = base.appendingPathComponent("setlist.json")
        do {soundRatings=try SoundRatingArchive.read(base.appendingPathComponent("sound-ratings.json"))}
        catch {ratingsRecoveryRequired=true;message="Saved ratings could not be read. Writes are blocked; recover the previous ratings in Settings."}
        do {soundFavorites=try SoundFavoriteArchive.read(base.appendingPathComponent("sound-favorites.json"))}
        catch {favoritesRecoveryRequired=true;message="Saved favorites could not be read. Writes are blocked; recover the previous favorites in Settings."}
        do {effectPresets=try EffectPresetArchive.read(base.appendingPathComponent("effect-presets.json"))}
        catch {presetsRecoveryRequired=true;message="Personal effect presets could not be read. Writes are blocked; recover the previous presets in Settings."}
        if let data=try? Data(contentsOf:base.appendingPathComponent("mainstage-import-report.json")),data.count<=2_000_000 {
            mainStageImportReport=try? JSONDecoder().decode(MainStagePatch.Report.self,from:data)
        }
        if let data=try? RecoverableSessionFile.read(base.appendingPathComponent("mainstage-authorized-folders.json"),limit:1_000_000),
           let folders=try? JSONDecoder().decode([MainStageAuthorizedFolder].self,from:data),folders.count<=8,
           folders.allSatisfy({!$0.bookmark.isEmpty && $0.bookmark.count<=128_000 && !$0.label.isEmpty && $0.label.count<=200}) {
            mainStageAuthorizedFolders=folders
        }
        do { librarySounds = try SoundLibrary(url: base.appendingPathComponent("sound-library.json")).read() }
        catch { libraryRecoveryRequired=true;message = "Could not read sound library: \(error.localizedDescription). Catalog writes are blocked to preserve it. Open Settings to recover the previous catalog." }
        if FileManager.default.fileExists(atPath: saveURL.path) {
            do { let data = try RecoverableSessionFile.read(saveURL); let loaded = try JSONDecoder().decode(Setlist.self, from: data); setlist = try loaded.upgraded(); if loaded.version < SetlistSchema.current { legacyData = data; legacyVersion = loaded.version } }
            catch {
                sessionRecoveryRequired = true
                if let schema = error as? SetlistError,
                   case let .unsupportedVersion(saved, supported) = schema, saved > supported.upperBound {
                    sessionSavedByNewerVersion = true
                    message = "Could not load the saved setlist: \(error.localizedDescription) Automatic saves are blocked to preserve it."
                } else {
                    message = "Could not load the saved setlist: \(error.localizedDescription). Automatic saves are blocked to preserve it. Open Settings to recover the previous session."
                }
            }
        }
        refreshArchivedImportNames();refreshImportedLibraryNames()
        let settingsURL = base.appendingPathComponent("settings.json")
        if let data = try? RecoverableSessionFile.read(settingsURL), let settings = try? JSONDecoder().decode(SessionSettings.self, from: data), settings.validate() {
            if let id=settings.selectedPatchID,let i=setlist.patches.firstIndex(where:{$0.id==id}) { selected=i }
            activeSnapshot=patch.snapshots.contains(where:{$0.id==settings.activeSnapshotID}) ? settings.activeSnapshotID : nil
            notesMode=settings.notesMode ?? false;modWheel=settings.modWheel ?? 1
            preferredAudioOutputUID = settings.audioOutputUID
            outputRoutingMode = settings.outputRoutingMode
            currentSetlistID = settings.activeSetlistID
            master = settings.master; reverb = settings.reverb; sharedHallReturn = settings.sharedHallReturn ?? 1; transition = settings.transition
            midiChannel = settings.midiChannel
            primarySourceID = settings.primarySourceID ?? -1; secondarySourceID = settings.secondarySourceID ?? -2
            secondaryChannel = settings.secondaryChannel ?? -1
            velocityMinimum = settings.velocityMinimum ?? 0; velocityMaximum = settings.velocityMaximum ?? 127
            midiSourceNames = settings.sourceNames ?? [:]
            // The click was removed from the performance UI. Keep legacy
            // settings decodable and retain external tempo tracking.
            metronome = false
            metronomeSettings = settings.metronomeSettings ?? MetronomeSettings()
            liveTempo = settings.liveTempo ?? patch.tempo
            preferredBufferFrames = settings.audioBufferFrames.map { UInt32(max(0, min(8192, $0))) }
            disableSilent = settings.disableSilent; showRanges = settings.showRanges
            keyboardPlayable = settings.keyboardPlayable ?? true
            showPlayedNotes = settings.showPlayedNotes ?? true
            dynamicMIDIRanges = settings.dynamicMIDIRanges ?? false
            showSoundMeters = settings.showSoundMeters ?? false
            tonicVelocitySelector=settings.tonicVelocitySelector ?? false;tonicTimbre=settings.tonicTimbre ?? 0;tonicLastRoot=settings.tonicLastRoot ?? 0;tonicSound=settings.tonicSound
            tonicCrossover=settings.tonicCrossover ?? 4
            tonicVoicing = settings.tonicVoicing ?? .defaultVoicing
            tonicGain = settings.tonicGain; tonicBrightness = settings.tonicBrightness; tonicShimmer = settings.tonicShimmer
        }
        recentSetlistIDs = SetlistRecents.read(base.appendingPathComponent("setlist-recents.json")).ids
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            do {
                let data = try RecoverableSessionFile.read(settingsURL)
                guard try JSONDecoder().decode(SessionSettings.self, from: data).validate() else { throw SetlistError.invalid }
            } catch {
                settingsRecoveryRequired = true
                message = "Saved settings could not be loaded. Automatic saves are blocked; use Settings to recover the previous copy."
            }
        }
        audio.onError = { [weak self] text in
            self?.message = text
            self?.refreshBlockedAudioUnits(includeCatalog: false)
        }
        audio.onGraphUnavailable = { [weak self] diagnostic in self?.handleGraphUnavailable(diagnostic) }
        audio.onLookaheadEligibilityLost = { [weak self] channel in self?.midiFX.clearLookaheadChannel(channel) }
        do {
            #if DEBUG
            if let error=Self.debugMIDIOutputStartupError {throw error}
            #endif
            midiOutput=try ExternalMIDIOutput()
        } catch {
            // Data-recovery instructions take precedence over an independent
            // MIDI-service startup failure; the existing session remains blocked.
            if message==nil {message=error.localizedDescription}
        }
        midiOutput?.onChange = { [weak self] in self?.refreshMIDIDestinations() }
        midiDestinations = midiOutput?.destinations ?? []
        // Exclude this app's virtual output before the input port starts, so a
        // renamed or looped port cannot feed StageKeys' output back into itself.
        if let own = midiOutput?.ownSourceID, own != 0 { midi.ignoreSources([own]) }
        midiFX.onNoteAt = { [weak self] channel, key, pitch, velocity, sourceID, at in
            guard let self, !self.patchLoading, self.started, self.patch.layers.indices.contains(channel) else { return }
            if let audition=self.audition,audition.isolatedLibrary,audition.index != channel{return}
            guard self.soloAllows(channel) || self.audition?.isolatedLibrary == true else{return}
            let l = self.playbackLayer(channel)
            let pitch = pitch + self.patch.transpose
            if let destination = l.midiDestinationID, (0...127).contains(pitch) {
                self.outputNotes[channel, default: [:]][key] = pitch
                self.sendMIDI(destination, 0x90 | UInt8(l.midiOutputChannel), UInt8(pitch), UInt8(max(1,min(127,Int(velocity * 127)))))
            } else { self.audio.noteOn(key: key, pitch: pitch, instrument: l.instrument, layer: channel, velocity: velocity,sourceID:sourceID,at:at) }
        }
        midiFX.onOffAt = { [weak self] channel, key, force, at in
            guard let self, self.patch.layers.indices.contains(channel) else { return }
            let l = self.playbackLayer(channel)
            if let destination = l.midiDestinationID, let pitch = self.outputNotes[channel]?.removeValue(forKey: key) {
                if force { self.sendMIDI(destination, 0xb0 | UInt8(l.midiOutputChannel), 64, 0) }
                self.sendMIDI(destination, 0x80 | UInt8(l.midiOutputChannel), UInt8(pitch), 0)
            } else { self.audio.noteOff(key: key, channel: channel, force: force, at: at) }
        }
        midi.onSourceEvent = { [weak self] source, status, a, b, time, fromPacket in self?.handleMIDI(status, a, b, source: source, at: time, fromPacket: fromPacket) }
        midi.onInventory = { [weak self] sources, devices in
            guard let self else { return }
            self.midiSources = sources; self.midiDevices = devices
            for source in sources { self.midiSourceNames[source.id] = source.name }
            let connected = sources.filter(\.connected)
            self.midiStatus = connected.isEmpty ? "Plug in a USB MIDI keyboard to connect automatically" : connected.map(\.name).joined(separator: " · ")
        }
        midi.onDisconnect = { [weak self] in self?.disconnectMIDI($0) }
        midi.onDevices = { [weak self] count, error in
            self?.deviceCount = count
            if let error { self?.midiStatus = error }
        }
        midi.start()
        #if os(macOS)
        for event in [NSApplication.willTerminateNotification] {
            notifications.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in self?.cancelAudition(); self?.cancelTransition(); self?.panic(); self?.save() })
        }
        notifications.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshMIDI() })
        notifications.append(NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.releaseScreenNotes(); self?.save() })
        #endif
        #if os(iOS)
        notifications.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            self?.stopAudio()
        })
        #endif
        notifications.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if AudioStartupRecovery.shouldRestartAfterConfigurationChange(started: self.started, engineRunning: self.audio.running) { self.handleAudioConfigurationChange() }
        })
    }
    func start() {
        guard !audioStartup.isStarting, audioStartup != .running else { return }
        audio.setSoundMetering(showSoundMeters)
        automaticAudioStartAllowed = true // Explicit Start/Retry resumes the session.
        audioAttempt = 0
        let generation = UUID()
        audioStartGeneration = generation
        attemptAudioStart(generation: generation)
    }
    func startAutomatically() {
        guard automaticAudioStartAllowed, audioStartup == .stopped else { return }
        start()
    }
    private func startIfStopped() {
        if audioStartup == .stopped { startAutomatically() }
    }
    private func attemptAudioStart(generation: UUID) {
        guard audioStartGeneration == generation else { return }
        audioAttempt += 1
        audioStartup = .starting(attempt: audioAttempt)
        do {
            if !restoredAudioOutput, !audio.offline {
                restoredAudioOutput = true
                if let uid = preferredAudioOutputUID { try? audio.deviceController.select(uid: uid) }
            }
            #if os(macOS)
            if !audio.offline && !audio.running { try prepareSavedOutputRouting() }
            #endif
            try audio.start()
        } catch {
            handleAudioStartFailure(error, generation: generation)
            return
        }
        audio.master(master);audio.space(reverb);audio.sharedHallLevel(sharedHallReturn)
        started = true
        audioStartup = .running
        let tonicBeforeRecall = tonic
        applyPatch()
        guard started && audio.running else { return }
        recallTonicPatch()
        if resumeTonicAfterAudioRecovery, tonic == tonicBeforeRecall, let root = tonic { playTonicNotes(root) }
        resumeTonicAfterAudioRecovery = false
        audio.clock(performedTempo,metronome); audio.metronome(metronome, settings: metronomeSettings); refreshAudioDevices(); restoreAudioBuffer()
    }
    private func handleGraphUnavailable(_ diagnostic: AudioChangeDiagnostic) {
        patchLoadGeneration = UUID(); patchLoading = false
        pendingLayerCommits.removeAll()
        guard started || audioStartup == .running else { return }
        audioStartGeneration = UUID(); audioAttempt = 0
        started = false
        let code = diagnostic.lastGraphFailure?.restart?.code ?? diagnostic.lastGraphFailure?.restoration?.code ?? diagnostic.errorCode
        audioStartup = .failed(AudioStartupFailure(kind: .graphRecoveryRequired, routeName: nil, code: code))
        cancelTransition()
        suspendPerformanceForUnexpectedAudioRecovery()
    }
    /// Keep musical pad/click intent across an unexpected failure, but revoke
    /// all sounding note/pedal/learn ownership until audio actually recovers.
    private func suspendPerformanceForUnexpectedAudioRecovery() {
        stopFollowingMIDIClock()
        resumeTonicAfterAudioRecovery = tonic != nil && tonicSound != nil
        let clickEnabled = metronome
        panic(preserveTonic: true); audio.panic(); pressedCCs.removeAll()
        metronome = clickEnabled
    }
    private func handleAudioStartFailure(_ error: Error, generation: UUID) {
        cancelTransition(pinImmediately: true)
        started = false
        suspendPerformanceForUnexpectedAudioRecovery()
        audio.stop()
        rememberAudioOutputName()
        let failure = AudioStartupClassifier.classify(error, routeName: lastAudioOutputName)
        if failure.recoverable, let delay = audioRetryPolicy.delay(afterFailedAttempt: audioAttempt) {
            audioStartup = .retrying(attempt: audioAttempt + 1, delay: delay, failure: failure)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.audioStartGeneration == generation else { return }
                self.attemptAudioStart(generation: generation)
            }
        } else {
            audioStartup = .failed(failure)
        }
    }
    func stopAudio() {
        stopFollowingMIDIClock()
        automaticAudioStartAllowed = false
        cancelTransition(pinImmediately: true)
        patchLoadGeneration = UUID(); patchLoading = false
        audio.cancelPendingConfigurations()
        pendingLayerCommits.removeAll()
        resumeTonicAfterAudioRecovery = false
        audioStartGeneration = UUID()
        audioAttempt = 0
        panic(); audio.stop(); audio.setPatchLoading(false)
        started = false
        audioStartup = .stopped
    }
    private func rememberAudioOutputName() {
        if let name = audioStatus?.name, !name.isEmpty { lastAudioOutputName = name; return }
        if let status = try? audio.deviceController.status(), !status.name.isEmpty { lastAudioOutputName = status.name }
    }
    private func handleAudioConfigurationChange() {
        guard started || audioStartup == .running else { return }
        cancelTransition(pinImmediately: true)
        let generation = UUID()
        audioStartGeneration = generation
        // Publish the stopped intent and release voices before the engine stops;
        // this also keeps a re-entrant configuration notification inert.
        started = false
        suspendPerformanceForUnexpectedAudioRecovery()
        audio.stop()
        audioAttempt = 0
        // The route may now be a different device, so re-apply the saved output
        // selection and hardware buffer on the restart. Both steps are no-ops
        // when no preference exists or the device already matches it.
        restoredAudioOutput = false
        restoredAudioBuffer = false
        audioStartup = .stopped
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.audioStartGeneration == generation, self.audioStartup == .stopped else { return }
            self.startAutomatically()
        }
    }
    /// Re-apply the saved hardware buffer once the engine is running. A device that
    /// no longer supports the saved size keeps its current buffer instead of failing.
    private func restoreAudioBuffer() {
        guard !restoredAudioBuffer, let frames = preferredBufferFrames, frames > 0,
              audioStatus?.canSetBuffer == true, audioStatus?.bufferFrames != frames else { return }
        restoredAudioBuffer = true
        // A device that rejects the saved size keeps its current buffer. Retain
        // the preference instead of erasing it, so the next route change can
        // apply it again once the saved device returns; one attempt per route.
        try? audio.deviceController.buffer(frameCount: frames)
        refreshAudioDevices()
    }
    /// Output channels of the selected device, or nil when the capability is not
    /// known. Read from the enumerated device rather than queried again, so the
    /// report cannot disagree with the device the user selected.
    var selectedOutputChannels: UInt32? {
        AudioOutputDevice.selectedChannels(in:audioOutputs,id:audioStatus?.deviceID,name:audioStatus?.name)
    }
    /// Stereo pairs the selected device reports.
    var availableOutputPairs: [FlexOutputPair] {
        FlexRouting.pairs(channels: selectedOutputChannels ?? 0)
    }
    var outputRoutingState: FlexRouteState {
        FlexRouting.state(pair: 0, channels: selectedOutputChannels)
    }
    var usableOutputPairCount: Int? {
        selectedOutputChannels.map { FlexRouting.pairs(channels: $0).count }
    }
    var hardwareSoundPairs: [FlexOutputPair] {
        FlexOutputLayout(mode: .perSound, channels: selectedOutputChannels)?.keysPairs ?? []
    }

    #if os(macOS)
    var runningOutputRoutingSummary: String {
        guard let layout = audio.activeOutputLayout else {
            return "Keys and pad share the system output."
        }
        switch layout.mode {
        case .mono: return "Keys → Output 1 · Tonic Pad → Output 2"
        case .stereo: return "Keys → Output 1–2 · Tonic Pad → Output 3–4"
        case .perSound: return "Keys use each patch’s assignments · Tonic Pad → Output 3–4"
        }
    }

    private func prepareSavedOutputRouting() throws {
        let channels = try? audio.deviceController.outputChannelCount()
        let layout = FlexOutputLayout(mode: outputRoutingMode, channels: channels)
        do {
            try audio.configureOutput(layout)
            if layout == nil, let mode = outputRoutingMode, mode != .stereo {
                outputRoutingNotice = "This device cannot supply the saved routing. Keys and pad share the system output until a compatible device is selected."
            } else { outputRoutingNotice = nil }
        } catch {
            try audio.configureOutput(nil)
            outputRoutingNotice = error.localizedDescription + " Keys and pad share the system output."
        }
    }

    func setOutputRoutingMode(_ mode: FlexRoutingMode) {
        let channels = selectedOutputChannels
        let layout = FlexOutputLayout(mode: mode, channels: channels)
        guard mode == .stereo || layout != nil else { return }
        guard mode != outputRoutingMode || layout != audio.activeOutputLayout else { return }
        let previous = audio.activeOutputLayout
        let wasRunning = audio.running
        let click = suspendPerformanceForAudioDeviceChange()
        audio.pauseForOutputChange()
        do {
            try audio.configureOutput(layout)
            if wasRunning { try audio.start() }
            outputRoutingMode = mode
            outputRoutingNotice = nil
            save()
        } catch {
            outputRoutingNotice = error.localizedDescription
            audio.pauseForOutputChange()
            do {
                try audio.configureOutput(previous)
                if wasRunning { try audio.start() }
            } catch {
                let diagnostic = audio.recordAudioDeviceFailure(error)
                message = diagnostic.localizedDescription
                started = false
                audioStartup = .stopped
                start()
            }
        }
        if audio.running { resumePerformanceAfterAudioDeviceChange(click: click) }
    }
    #endif

    func refreshAudioDevices() {
        guard !audio.offline else { return }
        do {
            audioOutputs=try AudioDeviceController.availableOutputs(); audioStatus=try audio.deviceController.status()
            if let name=audioStatus?.name, !name.isEmpty { lastAudioOutputName=name }
        }
        catch { message=error.localizedDescription }
    }
    func selectAudioOutput(_ id: UInt32) {
        let retryStart = audioStartup.isFailed
        let wasRunning = audio.running
        let clickEnabled = suspendPerformanceForAudioDeviceChange()
        // A terminal startup failure owns the cleared stopped state; only
        // restore the pad/click when audio remains running, was already stopped,
        // or an attempted retry succeeded.
        defer { if audio.running || (!wasRunning && !retryStart) { resumePerformanceAfterAudioDeviceChange(click: clickEnabled) } }
        do {
            #if os(macOS)
            let routingNeedsRebuild = audio.activeOutputLayout != nil || outputRoutingMode != nil
            defer {
                if routingNeedsRebuild && !retryStart && !audio.offline {
                    do {
                        try prepareSavedOutputRouting()
                        if wasRunning { try audio.start() }
                    } catch {
                        audio.pauseForOutputChange()
                        try? audio.configureOutput(nil)
                        if wasRunning { try? audio.start() }
                        outputRoutingNotice = error.localizedDescription
                        if wasRunning && !audio.running {
                            started = false
                            audioStartup = .stopped
                            start()
                        }
                    }
                }
            }
            if routingNeedsRebuild && !audio.offline {
                audio.pauseForOutputChange()
                try audio.configureOutput(nil)
            }
            #endif
            try audio.deviceController.select(deviceID:id); preferredAudioOutputUID = try audio.deviceController.outputUID(); restoredAudioOutput = true; refreshAudioDevices(); save()
            if retryStart { start() }
        }
        catch {
            let failure = audio.recordAudioDeviceFailure(error)
            message = failure.localizedDescription; refreshAudioDevices()
            if started && !audio.running { started=false; audioStartup = .stopped; start() }
        }
    }
    func setAudioBuffer(_ frames: UInt32) {
        let retryStart = audioStartup.isFailed
        let wasRunning = audio.running
        let clickEnabled = suspendPerformanceForAudioDeviceChange()
        defer { if audio.running || (!wasRunning && !retryStart) { resumePerformanceAfterAudioDeviceChange(click: clickEnabled) } }
        do {
            try audio.deviceController.buffer(frameCount:frames); preferredBufferFrames=frames; refreshAudioDevices(); save()
            if retryStart { start() }
        }
        catch {
            let failure = audio.recordAudioDeviceFailure(error)
            message = failure.localizedDescription; refreshAudioDevices()
            if started && !audio.running { started=false; audioStartup = .stopped; start() }
        }
    }
    func refreshMIDIDestinations() { midiDestinations = midiOutput?.refresh() ?? [] }
    /// Short middle C, for verifying a hardware or virtual output by listening or
    /// watching the receiving app's monitor.
    func testMIDIDestination(_ id: Int32) {
        sendMIDI(id, 0x90, 60, 100)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.sendMIDI(id, 0x80, 60, 0) }
    }
    func noteOn(_ note: Int, velocity: Float = 0.8, hardware: Bool = false) {
        guard !patchLoading, started, hardware || keyboardPlayable else { return }
        let key = note + (hardware ? 128 : 0)
        guard !held.contains(key) else { return }
        held.insert(key)
        for index in patch.layers.indices {
            let layer=playbackLayer(index)
            guard layer.loaded && (layer.low...layer.high).contains(note) && (!disableSilent || (!layer.muted && layer.gain > 0)) else { continue }
            let pitch = note + layer.effectiveTranspose
            midiFX.noteOn(channel: index, key: key, pitch: pitch, velocity: velocity)
        }
    }
    func noteOff(_ note: Int, hardware: Bool = false) { let key = note + (hardware ? 128 : 0); held.remove(key); for i in patch.layers.indices { midiFX.noteOff(channel: i, key: key) } }
    func isNoteHeld(_ note: Int) -> Bool { held.contains(note) || hardwareNotes.keys.contains { $0.note == note } }
    func isNoteHighlighted(_ note: Int) -> Bool { showPlayedNotes && isNoteHeld(note) }
    func refreshMIDI() { midi.start(); startIfStopped() }
    func automaticMIDI() { primarySourceID = -1; midiChannel = -1; secondarySourceID = -2; velocityMinimum = 0; velocityMaximum = 127; refreshMIDI(); save() }
    #if os(macOS)
    func openAudioMIDISetup() { NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/Utilities/Audio MIDI Setup.app")) }
    #endif
    func releaseScreenNotes() { for key in held.filter({ (0...127).contains($0) }) { noteOff(key) }; screenSustain = false; applySustain() }
    private func hardwareOn(source: Int32, channel: Int, note: Int, velocity: Float) {
        if !started { startIfStopped(); if !started { return } }
        guard !patchLoading else { return }
        let input = HardwareNote(source: source, channel: channel, note: note)
        if let old = hardwareNotes.removeValue(forKey: input) { releaseKey(old) }
        if nextHardwareKey >= Int(Int32.max)-1 { panic(); nextHardwareKey = 1024 }
        let key = nextHardwareKey; nextHardwareKey += 1; hardwareNotes[input] = key; held.insert(key)
        for i in patch.layers.indices {
            let l=playbackLayer(i)
            guard l.loaded && (l.low...l.high).contains(note) && (!disableSilent || (!l.muted && l.gain > 0)) else { continue }
            midiFX.noteOn(channel: i, key: key, pitch: note + l.effectiveTranspose, velocity: velocity,sourceID:source)
        }
    }
    private func hardwareOff(source: Int32, channel: Int, note: Int) {
        if let key = hardwareNotes.removeValue(forKey: HardwareNote(source: source, channel: channel, note: note)) { releaseKey(key) }
    }
    private func releaseKey(_ key: Int) { held.remove(key); for i in patch.layers.indices { midiFX.noteOff(channel: i, key: key) } }
    private func disconnectMIDI(_ source: Int32) {
        if pitchBendSource == source {pitchBendSource=nil;pitchBend=0;audio.pitchBend(0)}
        if source == midiClockSource { stopFollowingMIDIClock() }
        midiFX.releaseSource(source);audio.releaseSource(source)
        for input in Array(hardwareNotes.keys) where input.source == source {
            if let key = hardwareNotes.removeValue(forKey: input) {
                held.remove(key)
                for i in patch.layers.indices { midiFX.noteOff(channel: i, key: key,force:true); audio.noteOff(key: key, channel: i, force: true) }
            }
        }
        pedalSources = pedalSources.filter { $0.source != source }; mappedPedals = mappedPedals.filter { $0.source != source }; pressedCCs = pressedCCs.filter { $0.key.source != source }; applySustain()
    }
    func setSustain(_ value: Bool) { screenSustain = value; applySustain() }
    private func applySustain() { let value = screenSustain || !pedalSources.isEmpty || !mappedPedals.isEmpty; sustain = value; audio.sustain(value, layers: patch.layers.indices.map(playbackLayer))
        for l in patch.layers.indices.map(playbackLayer) { if let d = l.midiDestinationID { sendMIDI(d, 0xb0 | UInt8(l.midiOutputChannel), 64, value && !l.blockSustain ? 127 : 0) } } }
    /// A device/route transaction stops the engine and invalidates note
    /// ownership. The Tonic Pad and click are independent performance choices,
    /// so retain them and retrigger the pad only after audio is running again.
    private func suspendPerformanceForAudioDeviceChange() -> Bool {
        let clickEnabled = metronome
        panic(preserveTonic: true)
        audio.panic()
        // Preserve the model before any successful transaction calls save(),
        // and before startup recovery captures this preference on a retry.
        metronome = clickEnabled
        audio.metronome(false, settings: metronomeSettings)
        return clickEnabled
    }
    private func resumePerformanceAfterAudioDeviceChange(click clickEnabled: Bool) {
        metronome = clickEnabled
        guard let root = tonic, tonicSound != nil else { return }
        if audio.running { playTonicNotes(root) }
        else { resumeTonicAfterAudioRecovery = true }
    }
    func panic(preserveTonic:Bool=false,preserveEffectTails:Bool=false) { hardwareNotes.removeAll(); pedalSources.removeAll(); mappedPedals.removeAll(); screenSustain = false; midiFX.panic()
        // Panic returns the wheel to centre as well as releasing notes, so a
        // discarded bend cannot leave the next chord transposed.
        pitchBendSource=nil; pitchBend = 0; audio.pitchBend(0)
        audio.cancelCountIn()
        for l in patch.layers { if let d = l.midiDestinationID { for cc: UInt8 in [64,123,120] { sendMIDI(d, 0xb0 | UInt8(l.midiOutputChannel), cc, 0) } } }
        if preserveTonic && !preserveEffectTails {audio.clearSharedHall()}
        outputNotes.removeAll(); held.removeAll(); sustain = false; metronome = false; if preserveTonic {audio.sustain(false,layers:patch.layers);for channel in 0..<15 {audio.panic(channel:channel,preserveEffectTails:preserveEffectTails)}} else {tonic = nil;audio.panic()} }
    func choose(_ index: Int) {
        audio.withInstrumentCatalog { choosePrepared(index) }
    }
    private func choosePrepared(_ index: Int) {
        pluginInterfaceRequest=nil
        guard !patchLock, setlist.patches.indices.contains(index) else { return }
        if started || audio.running {
            do { try preparePatchActivation(setlist.patches[index]) }
            catch { message = error.localizedDescription; return }
        }
        cancelAudition(); cancelTransition(); panic(preserveTonic:true,preserveEffectTails:!setlist.patches[index].silencePrevious); capturePluginStates(); selected = index; activeSnapshot = nil
        snapshotUndo = nil
        if patch.silencePrevious { panic(preserveTonic:true) }
        if patch.visualMode != 0 { notesMode = patch.visualMode == 2 }
        // A locked patch recalls its own tempo without overwriting the shared
        // live tempo. Returning to an unlocked patch must therefore resume the
        // live tempo that was active before the locked patch was selected.
        if !started && !audio.running { audio.prepareOfflineEditing(); return }
        applyPatch(); recallTonicPatch(); audio.clock(performedTempo, metronome)
    }
    private func applyPatch(forceAudioUnitReload:Bool=false) {
        audio.withInstrumentCatalog { applyPreparedPatch(forceAudioUnitReload:forceAudioUnitReload) }
    }
    private func applyPreparedPatch(forceAudioUnitReload:Bool=false) {
        do { try audio.preparePatchResources(patch.layers);try audio.prepareSharedProcessingGraph(patch.effectiveSharedProcessing,layers:patch.layers) }
        catch { audio.rejectPatchChange(error); message = error.localizedDescription; return }
        synchronizeSolo()
        cancelTransition()
        let generation = UUID(); patchLoadGeneration = generation
        let patchID = patch.id
        // Native-only selection completes synchronously; retain its existing
        // tail behavior. AU patches need a gated asynchronous readiness window.
        patchLoading = patch.layers.contains { $0.external?.kind == .audioUnit }
        audio.setPatchLoading(patchLoading)
        var pending = Set(patch.layers.indices)
        var building = true
        var rejected = false
        func finish() {
            guard patchLoadGeneration == generation, patch.id == patchID, !building else { return }
            if rejected {
                patchLoadGeneration = UUID(); patchLoading = false
                let failure: Error = audio.lastChangeFailure.map { AudioChangeFailure(diagnostic: $0) }
                    ?? ExternalInstrumentError.invalidComponent
                audio.rejectPatchChange(failure)
                message = audio.lastChangeFailure.map { AudioChangeFailure(diagnostic: $0).localizedDescription }
            } else if pending.isEmpty {
                refreshLookaheadChannels()
                patchLoading = false; audio.setPatchLoading(false)
            }
        }
        pendingLayerCommits.removeAll()
        for i in patch.layers.indices {
            guard let file=patch.layers[i].external?.fileName,
                  let entry=librarySounds.first(where:{$0.id.hasPrefix("ableton-samples-") && $0.sound?.fileName == file}) else {continue}
            setlist.patches[selected].layers[i].name=SoundLibrary.cleanImportedName(patch.layers[i].name)
            if var sound=patch.layers[i].external {sound.name=SoundLibrary.cleanImportedName(sound.name);setlist.patches[selected].layers[i].external=sound}
            let old=patch.layers[i].importedRack
            if old == nil || (old?.translationVersion != 6 && old == entry.previousImportedRack) {
                setlist.patches[selected].layers[i].importedRack=entry.layer?.importedRack
                if patch.layers[i].midiProgram == nil && !patch.layers[i].octaveEffect {setlist.patches[selected].layers[i].midiProgram=entry.layer?.midiProgram}
                for snapshot in patch.snapshots.indices {
                    if var states=patch.snapshots[snapshot].sounds,states.indices.contains(i),states[i].importedRack == nil || states[i].importedRack == entry.previousImportedRack {
                        states[i].importedRack=entry.layer?.importedRack
                        if states[i].midiProgram == nil && !patch.layers[i].octaveEffect {states[i].midiProgram=entry.layer?.midiProgram}
                        setlist.patches[selected].snapshots[snapshot].sounds=states
                    }
                }
            }
        }
        cancelAudition()
        audio.setPatchVolume(patch.volumeDB)
        do {
            try audio.withGraphChanges {
                try audio.configureSharedProcessingGraph(patch.effectiveSharedProcessing,layers:patch.layers)
                for (i, l) in patch.layers.enumerated() {
                    configureMIDI(i, l)
                    let accepted = audio.configure(i, l, forceReload:forceAudioUnitReload && l.external?.kind == .audioUnit, shouldInstall: { [weak self] in
                        guard let self else { return false }
                        return self.patchLoadGeneration == generation && self.patch.id == patchID &&
                            self.patch.layers.indices.contains(i) && self.patch.layers[i] == l
                    }) { [weak self] success in
                        guard let self, self.patchLoadGeneration == generation, self.patch.id == patchID else { return }
                        pending.remove(i)
                        if !success { rejected = true } else { self.refreshLookaheadChannels() }
                        finish()
                    }
                    if !accepted { rejected = true }
                }
                configureTonic()
            }
        } catch {
            rejected = true
            message = audio.lastChangeFailure.map { AudioChangeFailure(diagnostic: $0).localizedDescription }
                ?? "Could not apply the patch audio. Check Audio Settings and retry."
        }
        // Graph restoration protects old mixer values. Apply the requested patch
        // levels/pans only after the final graph has restored its samplers.
        for (i, l) in patch.layers.enumerated() { audio.gain(i, l.loaded && !l.muted ? l.gain : 0) }
        audio.gain(15, tonicGain); updateToneFilters()
        building = false; finish()
    }
    func setRange(_ index: Int, low: Int, high: Int) {
        guard patch.layers.indices.contains(index),(0...127).contains(low),(low...127).contains(high) else{return}
        if !held.isEmpty { panic() }
        setlist.patches[selected].layers[index].low = low
        setlist.patches[selected].layers[index].high = high
    }
    func moveLayer(_ index: Int, _ destination: Int) {
        guard (0..<15).contains(index), (0..<15).contains(destination), index != destination else { return }
        panic(); cancelTransition()
        setlist.patches[selected].layers.swapAt(index, destination)
        for s in patch.snapshots.indices { setlist.patches[selected].snapshots[s].gains.swapAt(index, destination); if setlist.patches[selected].snapshots[s].sounds != nil { setlist.patches[selected].snapshots[s].sounds!.swapAt(index,destination) } }
        remapLayerAssignments([index:destination,destination:index])
        // The pending undo holds gains and sound states in the old layer order.
        snapshotUndo = nil
        applyPatch(); save()
    }
    func reorderLayer(_ source: Int, _ destination: Int) {
        guard patch.layers.indices.contains(source), patch.layers.indices.contains(destination), source != destination else { return }
        panic(); cancelTransition()
        var order = Array(patch.layers.indices); let moving = order.remove(at:source); order.insert(moving,at:destination)
        let old = patch
        setlist.patches[selected].layers = order.map { old.layers[$0] }
        for s in old.snapshots.indices {
            setlist.patches[selected].snapshots[s].gains = order.map { old.snapshots[s].gains[$0] }
            if let sounds = old.snapshots[s].sounds { setlist.patches[selected].snapshots[s].sounds = order.map { sounds[$0] } }
        }
        remapLayerAssignments(Dictionary(uniqueKeysWithValues:order.enumerated().map{($0.element,$0.offset)}))
        // The pending undo holds gains and sound states in the old layer order.
        snapshotUndo = nil
        applyPatch(); save()
    }
    private func remapLayerAssignments(_ positions:[Int:Int]) {
        setlist.assignments=setlist.assignments.mapValues{positions[$0] ?? $0}
        setlist.controlAssignments=setlist.controlAssignments?.mapValues{$0.remappingSoundPositions(positions)}
        if let target=learningTarget {learningTarget=target.remappingSoundPositions(positions)}
        if let index=learning {learning=positions[index] ?? index}
    }
    @Published private(set) var soloedLayerIDs:Set<UUID>=[]
    private var soloPatchID:UUID?
    func isSoloed(_ index:Int)->Bool {patch.layers.indices.contains(index) && soloedLayerIDs.contains(patch.layers[index].id)}
    private func soloAllows(_ index:Int)->Bool {soloedLayerIDs.isEmpty || isSoloed(index)}
    private func effectiveMIDIGain(_ index:Int,_ layer:Layer)->Float {soloAllows(index) && !layer.muted ? layer.gain:0}
    private func soloHasConflictingMIDI(_ ids:Set<UUID>)->Bool {
        guard !ids.isEmpty else{return false}
        return patch.layers.contains {active in
            guard ids.contains(active.id),let destination=active.midiDestinationID else{return false}
            return patch.layers.contains {other in
                guard let otherDestination=other.midiDestinationID else{return false}
                return !ids.contains(other.id) && other.midiOutputChannel==active.midiOutputChannel &&
                    (destination==otherDestination || destination==ExternalMIDIOutput.broadcastID || otherDestination==ExternalMIDIOutput.broadcastID)
            }
        }
    }
    /// Reordering follows stable strip identity; choosing another patch clears solo.
    private func synchronizeSolo() {
        if soloPatchID != patch.id {soloedLayerIDs=[];soloPatchID=patch.id}
        soloedLayerIDs.formIntersection(Set(patch.layers.filter(\.loaded).map(\.id)))
        if soloHasConflictingMIDI(soloedLayerIDs) {
            soloedLayerIDs=[]
            message="Solo cleared because external MIDI strips now share a destination/channel. Assign separate channels to solo them."
        }
        audio.setSoloChannels(Set(patch.layers.indices.filter{isSoloed($0)}))
        for (index,layer) in patch.layers.enumerated() {
            if let destination=layer.midiDestinationID {sendMIDI(destination,0xb0|UInt8(layer.midiOutputChannel),7,UInt8(max(0,min(127,Int(effectiveMIDIGain(index,layer)*127)))))}
        }
    }
    func toggleSolo(_ index:Int) {
        guard patch.layers.indices.contains(index),patch.layers[index].loaded else{return}
        var proposed=soloPatchID==patch.id ? soloedLayerIDs:[]
        let id=patch.layers[index].id
        if proposed.contains(id) {proposed.remove(id)} else {proposed.insert(id)}
        if soloHasConflictingMIDI(proposed) {
            message="Solo cannot isolate strips sharing an external MIDI destination/channel. Assign separate MIDI channels first.";return
        }
        cancelAudition();cancelTransition()
        // Newly excluded sources release their notes/tails; removing solo never
        // replays old notes. Selected sources continue without retriggering.
        for channel in patch.layers.indices where patch.layers[channel].loaded && !proposed.isEmpty && !proposed.contains(patch.layers[channel].id) {
            midiFX.panic(channel:channel);audio.panic(channel:channel)
            let layer=patch.layers[channel]
            if let destination=layer.midiDestinationID {
                sendMIDI(destination,0xb0|UInt8(layer.midiOutputChannel),64,0)
                sendMIDI(destination,0xb0|UInt8(layer.midiOutputChannel),123,0)
                sendMIDI(destination,0xb0|UInt8(layer.midiOutputChannel),120,0)
            }
        }
        soloPatchID=patch.id;soloedLayerIDs=proposed;synchronizeSolo();applySustain()
    }
    func setGain(_ index: Int, _ value: Float) {
        guard patch.layers.indices.contains(index),value.isFinite,(0...1).contains(value) else{return}
        cancelTransition(); activeSnapshot = nil
        setlist.patches[selected].layers[index].gain = value
        let layer = patch.layers[index]; audio.gain(index, layer.muted ? 0 : value)
        if let d = layer.midiDestinationID { sendMIDI(d, 0xb0 | UInt8(layer.midiOutputChannel), 7, UInt8(max(0,min(127,Int(effectiveMIDIGain(index,layer)*127))))) }
    }
    func mute(_ index: Int) {
        guard patch.layers.indices.contains(index) else{return}
        cancelTransition()
        setlist.patches[selected].layers[index].muted.toggle()
        let l = patch.layers[index]; audio.gain(index, l.muted ? 0 : l.gain); if let d = l.midiDestinationID { sendMIDI(d, 0xb0 | UInt8(l.midiOutputChannel), 7, UInt8(Int(effectiveMIDIGain(index,l)*127))) }
    }
    func renamePatch(_ name:String) {let value=name.trimmingCharacters(in:.whitespacesAndNewlines);guard !patchLock,!value.isEmpty,value.count<=200 else{return};setlist.patches[selected].name=value;save()}
    func addPatch(_ name:String = "New Patch") {
        let name=name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !patchLock,setlist.patches.count<128,!name.isEmpty,name.count<=200 else { return }
        cancelTransition()
        var new=Patch(name:name,layers:(0..<15).map{_ in Layer.empty()},snapshots:[])
        new.programChangeEnabled=false
        setlist.patches.append(new);choose(setlist.patches.count-1);save()
    }
    func availableLibraryPatches()->[(String,Patch)] {
        var choices=setlist.patches.map{(setlist.name,$0)}
        do { let library=try localSetlistLibrary();for item in savedSetlists where item.id != currentSetlistID { let saved=try library.load(id:item.id);choices += saved.patches.map{(saved.name,$0)} } }
        catch { message=error.localizedDescription }
        return choices
    }
    func addLibraryPatch(_ source:Patch) {
        guard !patchLock,setlist.patches.count<128 else{return}
        var copy=source.duplicate();copy.name=source.name;copy.programChangeEnabled=false;copy.programChangeNumber=nil
        setlist.patches.append(copy);choose(setlist.patches.count-1);save()
    }
    /// Explicit authored native stage; archived source buses never call this.
    @discardableResult func setSharedProcessing(_ stage:SharedProcessingStage?)->Bool {
        guard !patchLock else{return false}
        do {
            try audio.prepareSharedProcessing(stage,layers:patch.layers)
            cancelAudition()
            if started || audio.running {
                try audio.withGraphChanges {try audio.configureSharedProcessing(stage,layers:patch.layers)}
            } else {audio.prepareOfflineEditing()}
            setlist.patches[selected].sharedProcessing=stage
            setlist.patches[selected].sharedProcessingGraph=nil
            save();return true
        } catch {message=error.localizedDescription;return false}
    }
    @discardableResult func setSharedProcessingGraph(_ plan:SharedProcessingGraphPlan?)->Bool {
        guard !patchLock else{return false}
        do {
            try audio.prepareSharedProcessingGraph(plan,layers:patch.layers)
            cancelAudition()
            if started || audio.running {
                try audio.withGraphChanges {try audio.configureSharedProcessingGraph(plan,layers:patch.layers)}
            } else {audio.prepareOfflineEditing()}
            setlist.patches[selected].sharedProcessingGraph=plan
            setlist.patches[selected].sharedProcessing=nil
            save();return true
        } catch {message=error.localizedDescription;return false}
    }
    func setPatchVolume(_ db:Float) { guard db.isFinite else {return};setlist.patches[selected].volumeDB=max(-24,min(12,db));audio.setPatchVolume(patch.volumeDB);save() }
    /// Patch Settings Program Change opt-in. An absent legacy flag reads as off;
    /// enabling a patch without a stored number assigns one explicit, unclaimed
    /// MIDI value once instead of leaving selection implicit at runtime.
    func setProgramChangeEnabled(_ enabled:Bool) {
        guard setlist.patches.indices.contains(selected) else { return }
        setlist.patches[selected].programChangeEnabled=enabled
        guard enabled,!ProgramChangeMapping.isValid(setlist.patches[selected].programChangeNumber) else { return }
        let taken=Set(setlist.patches.indices.filter{$0 != selected && setlist.patches[$0].programChangeEnabled == true}.compactMap{setlist.patches[$0].programChangeNumber})
        setlist.patches[selected].programChangeNumber=ProgramChangeMapping.defaultNumber(preferring:selected,taken:taken)
    }
    func setProgramChangeNumber(_ value:Int) {
        guard ProgramChangeMapping.isValid(value),setlist.patches.indices.contains(selected) else { return }
        setlist.patches[selected].programChangeEnabled=true
        setlist.patches[selected].programChangeNumber=value
    }

    func duplicate() { guard setlist.patches.count < 128 else { return }; capturePluginStates(); let p = patch.duplicate(); setlist.patches.insert(p, at: selected + 1); choose(selected + 1); save() }
    func removePatch() {
        guard !patchLock, setlist.patches.count > 1 else { return }
        // The item after the removal index wins, or the predecessor for the
        // last item. Admit it before deleting or silencing the current patch.
        let successor = selected == setlist.patches.count - 1 ? selected - 1 : selected + 1
        if started || audio.running {
            do { try preparePatchActivation(setlist.patches[successor]) }
            catch { message = error.localizedDescription; return }
        }
        cancelAudition(); panic(); cancelTransition()
        setlist.patches.remove(at: selected)
        selected = min(selected, setlist.patches.count - 1); activeSnapshot = nil
        if patch.visualMode != 0 { notesMode = patch.visualMode == 2 }
        if !started && !audio.running { audio.prepareOfflineEditing() }
        else { applyPatch(); recallTonicPatch(); audio.clock(performedTempo, metronome) }
        save()
    }
    func saveSnapshot() { captureSnapshot(patch.snapshots.firstIndex(where: { $0.isEmptySlot }) ?? patch.snapshots.count) }
    func recall(_ snapshot: Snapshot) {
        guard !snapshot.isEmptySlot else { return }
        guard !patchLoading else { message = "Wait for the patch to finish loading before recalling a snapshot."; return }
        let performanceWasRunning = started && audio.running
        guard snapshot.seconds.map({ $0.isFinite && $0 >= 0 }) ?? true,
              snapshot.beats.map({ $0.isFinite && $0 >= 0 }) ?? true,
              snapshot.gains.count == patch.layers.count,
              snapshot.gains.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              snapshot.sounds.map({ $0.count == patch.layers.count }) ?? true,
              snapshotDuration(snapshot).isFinite, snapshotDuration(snapshot) >= 0 else {
            message = "This snapshot contains invalid sound or transition settings."
            return
        }
        if let states = snapshot.sounds {
            for (i, state) in states.enumerated() where patch.layers[i].external?.kind == .audioUnit && state.belongs(to: patch.layers[i].external) && state.pluginState != nil && state.pluginState != patch.layers[i].pluginState {
                guard audio.loadedUnit(channel: i, sound: patch.layers[i].external) != nil else {
                    message = "Wait for the Audio Unit to finish loading before recalling its saved state."
                    return
                }
            }
        }
        cancelAudition()
        cancelTransition()
        let initialSounds = patch.layers.map(SnapshotSoundState.init)
        let initialWheel = modWheel, initialTonicGain = tonicGain, initialBrightness = tonicBrightness
        if let states = snapshot.sounds {
            var proposed: [Int: SnapshotSoundState] = [:]
            for (i, state) in states.enumerated() where patch.layers.indices.contains(i) {
                proposed[i] = SnapshotMorph.interpolateSound(from: initialSounds[i], to: state, fraction: 0)
            }
            guard audio.applySnapshotStates(proposed, restorePluginStates: true) else { return }
            for (i, state) in proposed {
                setlist.patches[selected].layers[i].effects = state.effects
                setlist.patches[selected].layers[i].importedRack = state.importedRack
                setlist.patches[selected].layers[i].pan = state.pan
                setlist.patches[selected].layers[i].midiProgram = state.midiProgram
                setlist.patches[selected].layers[i].midiEffectEnabled = state.midiEffectEnabled
                if let data = state.pluginState, patch.layers[i].external?.kind == .audioUnit,
                   state.belongs(to: patch.layers[i].external) {
                    setlist.patches[selected].layers[i].pluginState = data
                }
                configureMIDI(i, patch.layers[i])
            }
        }
        activeSnapshot = snapshot.id
        if let shimmer=snapshot.tonicShimmer { tonicShimmer=shimmer }
        if let timbre=snapshot.tonicTimbre {tonicTimbre=min(timbre,tonicNames.count-1)}
        if let root=snapshot.tonicRoot {selectTonicRoot(root)}
        if let enabled=snapshot.tonicEnabled {
            if enabled,tonic == nil {toggleTonic(tonicLastRoot)}
            else if !enabled,let root=tonic {toggleTonic(root)}
        }
        guard !performanceWasRunning || (started && audio.running) else { activeSnapshot = nil; return }
        let initial = patch.layers.map { $0.muted ? 0 : $0.gain }
        for i in self.patch.layers.indices {
            setlist.patches[selected].layers[i].muted = false
            setlist.patches[selected].layers[i].gain = initial[i]
            audio.gain(i, snapshot.gains[i], seconds: snapshotDuration(snapshot))
        }
        let generation = snapshotTransitionGeneration
        let patchID = patch.id, layerIDs = patch.layers.map(\.id)
        let began = ProcessInfo.processInfo.systemUptime, duration = Double(snapshotDuration(snapshot))
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 1.0/30, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard self.snapshotTransitionGeneration == generation else { timer.invalidate(); return }
            guard self.patch.id == patchID, self.patch.layers.map(\.id) == layerIDs, self.activeSnapshot == snapshot.id else {
                timer.invalidate(); self.snapshotTimer = nil; self.snapshotTransitionGeneration = UUID()
                if self.activeSnapshot == snapshot.id { self.activeSnapshot = nil }
                return // Never pin/write controls belonging to a replacement document.
            }
            guard !performanceWasRunning || (self.started && self.audio.running) else {
                self.cancelTransition(pinImmediately: true); return
            }
            let fraction = min(1, max(0, ProcessInfo.processInfo.systemUptime - began) / max(0.01, duration))
            if let states = snapshot.sounds {
                var proposed: [Int: SnapshotSoundState] = [:]
                for (i, target) in states.enumerated() where self.patch.layers.indices.contains(i) {
                    let previous = self.patch.layers[i]
                    let state = SnapshotMorph.interpolateSound(from: initialSounds[i], to: target, fraction: Float(fraction))
                    if previous.effects != state.effects || previous.pan != state.pan || previous.importedRack != state.importedRack { proposed[i] = state }
                }
                guard self.audio.applySnapshotStates(proposed) else {
                    timer.invalidate()
                    if self.snapshotTransitionGeneration == generation { self.cancelTransition(pinImmediately: true) }
                    return
                }
                for (i, state) in proposed {
                    self.setlist.patches[self.selected].layers[i].effects = state.effects
                    self.setlist.patches[self.selected].layers[i].importedRack = state.importedRack
                    self.setlist.patches[self.selected].layers[i].pan = state.pan
                }
            }
            for i in self.patch.layers.indices { self.setlist.patches[self.selected].layers[i].gain = initial[i] + Float(fraction) * (snapshot.gains[i] - initial[i]); if self.patch.layers[i].external != nil { self.audio.gain(i, self.patch.layers[i].gain) }; if let d = self.patch.layers[i].midiDestinationID { self.sendMIDI(d, 0xb0 | UInt8(self.patch.layers[i].midiOutputChannel), 7, UInt8(max(0,min(127,Int(self.effectiveMIDIGain(i,self.patch.layers[i])*127))))) } }
            if let target = snapshot.modulation { self.modWheel = SnapshotMorph.interpolateFloat(from: initialWheel, to: target, fraction: Float(fraction)) }
            if let target = snapshot.tonicLevel { self.tonicGain = SnapshotMorph.interpolateFloat(from: initialTonicGain, to: target, fraction: Float(fraction)) }
            if let target = snapshot.tonicBrightness { self.tonicBrightness = SnapshotMorph.interpolateFloat(from: initialBrightness, to: target, fraction: Float(fraction)) }
            if fraction >= 1 {
                timer.invalidate(); self.snapshotTimer = nil; self.snapshotTransitionGeneration = UUID()
            }
        }
    }
    func snapshotDuration(_ snapshot: Snapshot) -> Float {
        if let beats = snapshot.beats { return min(30, beats * 60 / Float(performedTempo)) }
        return snapshot.seconds ?? transition
    }
    private struct PendingLayerCommit {
        let token: UUID
        let patchID: UUID
        var openEditor = false
    }
    private var pendingLayerCommits: [Int: PendingLayerCommit] = [:]
    func commitLayer(_ index: Int, _ layer: Layer, preserveHeldNotes: Bool = false, sharedProcessing:SharedProcessingGraphPlan? = nil, replaceSharedProcessing:Bool=false) {
        guard patch.layers.indices.contains(index) else{return}
        var validation=Setlist();validation.patches=[Patch(name:"Sound Edit",layers:[layer],snapshots:[])]
        let oldGraph=patch.effectiveSharedProcessing
        if replaceSharedProcessing {var candidate=patch;candidate.layers[index]=layer;candidate.sharedProcessing=nil;candidate.sharedProcessingGraph=sharedProcessing;validation.patches=[candidate]}
        guard (try? validation.validate()) != nil else{message="The sound edit contains unsupported or invalid settings. The previous sound was retained.";return}
        do { try audio.prepareSoundChange(index, layer, checkInstallation: started || audio.running) }
        catch { message = error.localizedDescription; return }
        cancelAudition()
        pendingLayerCommits[index] = nil
        let previous = patch.layers[index]
        if !started && !audio.running {
            audio.prepareOfflineEditing()
            finishLayerAndGraph(index,layer,previous:previous,preserveHeldNotes:preserveHeldNotes,sharedProcessing:sharedProcessing,replaceSharedProcessing:replaceSharedProcessing)
            return
        }
        if layer.external?.kind == .audioUnit {
            let pending = PendingLayerCommit(token: UUID(), patchID: patch.id)
            pendingLayerCommits[index] = pending
            audio.configure(index, layer, shouldInstall: { [weak self] in
                guard let self else { return false }
                return self.pendingLayerCommits[index]?.token == pending.token && self.patch.id == pending.patchID &&
                    self.patch.layers.indices.contains(index) && self.patch.layers[index] == previous && (!replaceSharedProcessing || self.patch.effectiveSharedProcessing==oldGraph)
            }) { [weak self] success in
                guard let self, let current = self.pendingLayerCommits[index], current.token == pending.token else { return }
                self.pendingLayerCommits[index] = nil
                guard success, self.patch.id == pending.patchID, self.patch.layers.indices.contains(index),
                      self.patch.layers[index] == previous else { return }
                guard !replaceSharedProcessing || self.patch.effectiveSharedProcessing==oldGraph else{return}
                if replaceSharedProcessing {
                    do {var layers=self.patch.layers;layers[index]=layer;try self.audio.withGraphChanges{try self.audio.configureSharedProcessingGraph(sharedProcessing,layers:layers)}}
                    catch {self.audio.rejectPatchChange(error);self.message=error.localizedDescription;return}
                }
                self.finishLayerAndGraph(index,layer,previous:previous,preserveHeldNotes:preserveHeldNotes,sharedProcessing:sharedProcessing,replaceSharedProcessing:replaceSharedProcessing)
                if current.openEditor { self.requestPluginInterface(index); self.pluginInterfaceReady = UUID() }
            }
            return
        }
        if replaceSharedProcessing {
            do {
                var layers=patch.layers;layers[index]=layer
                try audio.withGraphChanges {
                    try audio.configureSharedProcessingGraph(sharedProcessing,layers:layers)
                    guard audio.configure(index,layer) else{throw ExternalInstrumentError.unsupportedFormat}
                }
            } catch {message=error.localizedDescription;return}
        } else {guard audio.configure(index, layer) else { return }}
        finishLayerAndGraph(index,layer,previous:previous,preserveHeldNotes:preserveHeldNotes,sharedProcessing:sharedProcessing,replaceSharedProcessing:replaceSharedProcessing)
    }
    private func finishLayerAndGraph(_ index:Int,_ layer:Layer,previous:Layer,preserveHeldNotes:Bool,sharedProcessing:SharedProcessingGraphPlan?,replaceSharedProcessing:Bool) {
        if replaceSharedProcessing {setlist.patches[selected].sharedProcessingGraph=sharedProcessing;setlist.patches[selected].sharedProcessing=nil}
        finishLayerCommit(index,layer,previous:previous,preserveHeldNotes:preserveHeldNotes)
    }
    private func finishLayerCommit(_ index: Int, _ layer: Layer, previous: Layer, preserveHeldNotes: Bool = false) {
        let sourceChanged = previous.instrument != layer.instrument || previous.external != layer.external || previous.midiDestinationID != layer.midiDestinationID
        if sourceChanged {
            snapshotUndo = nil
            for s in patch.snapshots.indices {
                if setlist.patches[selected].snapshots[s].sounds != nil { setlist.patches[selected].snapshots[s].sounds![index] = SnapshotSoundState(layer) }
                if !layer.loaded { setlist.patches[selected].snapshots[s].gains[index] = 0 }
            }
        }
        if !preserveHeldNotes && requiresNoteReset(from:previous,to:layer) { midiFX.panic(channel:index); audio.panic(channel:index) }
        if previous.id != layer.id {setlist.patches[selected].remapLayerReferences([previous.id:layer.id])}
        cancelTransition(); setlist.patches[selected].layers[index] = layer
        synchronizeSolo()
        configureMIDI(index, layer)
        audio.gain(index, layer.loaded && !layer.muted ? layer.gain : 0); updateToneFilters(); save()
    }
    func removeSound(_ index: Int) {
        guard patch.layers.indices.contains(index) else{return}
        var l = Layer.empty(); l.id = patch.layers[index].id; commitLayer(index, l)
    }
    func toggleMIDIEffect(_ index: Int) { guard patch.layers.indices.contains(index) else{return};var l = patch.layers[index]; l.midiEffectEnabled.toggle(); commitLayer(index,l) }
    /// Reconfigures one effect and optionally persists the change.
    @discardableResult
    func setEffect(_ index: Int, _ slot: Int, _ effect: AudioEffect, saveChanges: Bool = true) -> Bool {
        guard patch.layers.indices.contains(index),patch.layers[index].effects.indices.contains(slot),
              effect.validate(),patch.layers[index].effects[slot] != effect else{return false}
        var proposed = patch.layers[index]
        proposed.effects[slot] = effect
        if !started && !audio.running { audio.prepareOfflineEditing() }
        else { guard audio.configureSnapshot(index, effects: proposed.effects, pan: proposed.pan, importedRack: proposed.importedRack ?? proposed.external?.nativeSampler?.rack) else { return false } }
        cancelTransition()
        let changedKind = patch.layers[index].effects[slot].kind != effect.kind
        if changedKind {
            snapshotUndo = nil
            let staleAssignments = setlist.controlAssignments?.compactMap { cc, target -> Int? in
                switch target {
                case .effectEnabled(let layer, let effectSlot, _),
                     .effectParameter(let layer, let effectSlot, _, _):
                    return layer == index && effectSlot == slot ? cc : nil
                default: return nil
                }
            } ?? []
            if !staleAssignments.isEmpty {
                for cc in staleAssignments { setlist.controlAssignments?.removeValue(forKey: cc) }
                if setlist.controlAssignments?.isEmpty == true { setlist.controlAssignments = nil }
                message = "The effect changed; learned assignments for its previous controls were cleared."
            }
            for i in patch.snapshots.indices {
                if setlist.patches[selected].snapshots[i].sounds == nil { setlist.patches[selected].snapshots[i].sounds = patch.layers.map(SnapshotSoundState.init) }
                setlist.patches[selected].snapshots[i].sounds![index].effects[slot] = effect
            }
        }
        setlist.patches[selected].layers[index].effects[slot] = effect
        updateToneFilters()
        if saveChanges { save() }
        return true
    }
    private func scheduleMIDIEffectSave() {
        midiEffectSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.midiEffectSaveWork = nil
            self.save()
        }
        midiEffectSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
    /// Move a snapshot slot. The pending undo names a slot by index, so a move
    /// invalidates it instead of letting it overwrite whatever now sits there.
    func moveSnapshot(_ index: Int, _ destination: Int) {
        guard patch.snapshots.indices.contains(index), patch.snapshots.indices.contains(destination), index != destination else { return }
        snapshotUndo = nil
        setlist.patches[selected].snapshots.swapAt(index, destination)
        save()
    }
    func clearSnapshot(_ index: Int) {
        guard patch.snapshots.indices.contains(index) else { return }
        cancelTransition()
        let oldID = patch.snapshots[index].id
        let replaced = patch.snapshots[index]
        var empty = Snapshot(name: "Snapshot \(index + 1)", gains: patch.layers.map { _ in 0 })
        empty.emptySlot = true
        setlist.patches[selected].snapshots[index] = empty
        if activeSnapshot == oldID { activeSnapshot = nil }
        snapshotUndo = replaced.isEmptySlot ? nil:SnapshotUndo(patchID: patch.id, action: "Clear Snapshot \(index + 1)", index: index, snapshot: replaced)
        save()
    }
    func captureSnapshot(_ index: Int) {
        guard (0..<16).contains(index) else { return }
        cancelTransition()
        capturePluginStates()
        let gains = patch.layers.map { $0.loaded && !$0.muted ? $0.gain : 0 }
        while setlist.patches[selected].snapshots.count <= index {
            let slot = setlist.patches[selected].snapshots.count
            var empty = Snapshot(name: "Snapshot \(slot + 1)", gains: patch.layers.map { _ in 0 })
            empty.emptySlot = true
            setlist.patches[selected].snapshots.append(empty)
        }
        let replaced = patch.snapshots[index]
        setlist.patches[selected].snapshots[index].emptySlot = nil
        setlist.patches[selected].snapshots[index].gains = gains
        activeSnapshot = patch.snapshots[index].id
        if let snapshotIndex = patch.snapshots.firstIndex(where: { $0.id == activeSnapshot }) {
            setlist.patches[selected].snapshots[snapshotIndex].sounds = patch.layers.map(SnapshotSoundState.init)
            setlist.patches[selected].snapshots[snapshotIndex].modulation = modWheel
            setlist.patches[selected].snapshots[snapshotIndex].tonicEnabled = tonic != nil
            setlist.patches[selected].snapshots[snapshotIndex].tonicRoot = tonicLastRoot
            setlist.patches[selected].snapshots[snapshotIndex].tonicLevel = tonicGain
            setlist.patches[selected].snapshots[snapshotIndex].tonicBrightness = tonicBrightness
            setlist.patches[selected].snapshots[snapshotIndex].tonicShimmer = tonicShimmer
            setlist.patches[selected].snapshots[snapshotIndex].tonicTimbre = tonicTimbre
        }
        snapshotUndo = replaced.isEmptySlot ? nil:SnapshotUndo(patchID: patch.id, action: "Capture over Snapshot \(index + 1)", index: index, snapshot: replaced)
        save()
    }
    /// Restore the slot the last capture or clear replaced. The undo is consumed
    /// even when it belongs to another patch, so a stale entry can never be
    /// applied to the document that replaced it.
    func undoSnapshotChange() {
        guard let undo=snapshotUndo else{return}
        snapshotUndo=nil
        guard undo.patchID==patch.id,patch.snapshots.indices.contains(undo.index) else{return}
        if activeSnapshot == patch.snapshots[undo.index].id {
            cancelTransition(); activeSnapshot=nil
        }
        setlist.patches[selected].snapshots[undo.index]=undo.snapshot
        save()
    }
    func updateTempo(_ value: Double) {
        let tempo = PatchTransposition.clampTempo(value)
        // Store the bounded internal tempo even while the external clock is
        // running. Stop restores this value instead of the pre-edit tempo; the
        // edit must not replace the external BPM while sync is active.
        liveTempo = tempo
        setlist.patches[selected].tempo = tempo
        if metronomeSettings.followsMIDIClock, let clockTempo {
            audio.clock(clockTempo, metronome); midiFX.updateTempo(clockTempo)
            return
        }
        audio.clock(tempo, metronome); midiFX.updateTempo(tempo)
    }
    /// Locking keeps the patch's own tempo and recalls it with the patch;
    /// unlocking keeps the tempo currently being played for the whole session.
    func setTempoLocked(_ locked: Bool) {
        // Resolve the stored tempo before the flag changes. Do not use
        // `performedTempo` here: during clock sync it reports the external BPM,
        // which must never be written into patch or live session storage.
        let stored = PatchTransposition.resolvedTempo(locked: patch.tempoLocked, patchTempo: patch.tempo, liveTempo: liveTempo)
        setlist.patches[selected].tempoLocked = locked
        setlist.patches[selected].tempo = stored
        liveTempo = stored
        audio.clock(performedTempo, metronome); midiFX.updateTempo(performedTempo)
        save()
    }
    func setTranspose(_ value: Int) {
        let bounded = PatchTransposition.clampTranspose(value)
        setlist.patches[selected].transpose = bounded
        setlist.patches[selected].hearIn = (patch.playIn + bounded + 120) % 12
        setlist.patches[selected].octaveShift = PatchTransposition.octave(forTranspose: bounded, playIn: setlist.patches[selected].playIn, hearIn: setlist.patches[selected].hearIn, direction: patch.keyDirectionResolved)
    }
    func transpose(play: Int, hear: Int) {
        setlist.patches[selected].playIn = PatchTransposition.clampKey(play)
        setlist.patches[selected].hearIn = PatchTransposition.clampKey(hear)
        applyKeyChange(); save()
    }
    func setPlayKey(_ key: Int) { setlist.patches[selected].playIn = PatchTransposition.clampKey(key); applyKeyChange(); save() }
    func setHearKey(_ key: Int) { setlist.patches[selected].hearIn = PatchTransposition.clampKey(key); applyKeyChange(); save() }
    func setKeyDirection(_ direction: KeyDirection) { setlist.patches[selected].keyDirection = direction; applyKeyChange(); save() }
    func setOctaveShift(_ octave: Int) { setlist.patches[selected].octaveShift = PatchTransposition.clampOctave(octave); applyKeyChange(); save() }
    /// Recomputes the single playback value from Play In, Hear In, direction and
    /// octave. Authored Easy Chord/Sequencer notes are never rewritten, so
    /// repeated key changes cannot accumulate drift.
    private func applyKeyChange() {
        let p = patch
        setlist.patches[selected].transpose = PatchTransposition.semitones(playIn: p.playIn, hearIn: p.hearIn, direction: p.keyDirectionResolved, octave: p.octaveShiftResolved)
    }
    private func cancelTransition(pinImmediately: Bool = false) {
        snapshotTransitionGeneration = UUID()
        guard snapshotTimer != nil else { return }
        snapshotTimer?.invalidate(); snapshotTimer = nil; activeSnapshot = nil
        for (i, l) in patch.layers.enumerated() { audio.gain(i, l.muted ? 0 : l.gain, seconds: pinImmediately ? 0 : 0.025) }
    }
    func toggleTonic(_ root: Int) {
        guard started,(0..<12).contains(root) else{return}
        guard tonicSound != nil else {message="Choose or import a pad sound before turning on Tonic Pad.";return}
        if tonic==root {stopTonicNotes();tonicLastRoot=root;tonic=nil;return}
        tonicLastRoot=root;tonic=root;playTonicNotes(root)
    }
    func tapTempo() {
        let now = Date()
        if let last = lastTaps.last, now.timeIntervalSince(last) > 3 { lastTaps.removeAll() }
        lastTaps.append(now); lastTaps = Array(lastTaps.suffix(5))
        if lastTaps.count >= 2 { let interval = now.timeIntervalSince(lastTaps[0]) / Double(lastTaps.count - 1); updateTempo(min(300, max(20, (60 / interval).rounded()))) }
    }
    func applyImportedController(_ controller:Int,value:UInt8,channel:Int) {
        guard (0...127).contains(controller),(0...15).contains(channel),![120,123].contains(controller) else{return}
        for index in patch.layers.indices where patch.layers[index].loaded {
            var layer=patch.layers[index],changed=false
            if controller==64 && layer.blockSustain {continue}
            audio.externalRack?.control(channel:index,controller:UInt8(controller),value:value)
            if var rack=layer.importedRack,rack.applyMIDI(controller:controller,value:Float(value),channel:channel) {
                layer.importedRack=rack;changed=true
            }
            if var source=layer.mainStageSource,source.applyMIDI(controller:controller,value:Float(value),channel:channel) {
                let previous=layer.mainStageSource!.effects
                for (slot,sourceIndex) in source.selectedAudio.enumerated() where layer.effects.indices.contains(slot) && source.effects.indices.contains(sourceIndex) {
                    guard previous.indices.contains(sourceIndex),layer.effects[slot].kind==previous[sourceIndex].kind,
                          source.effects[sourceIndex].kind==previous[sourceIndex].kind else{continue}
                    var visible=layer.effects[slot],values=visible.values
                    let before=previous[sourceIndex].values,after=source.effects[sourceIndex].values
                    for parameter in after.indices where before.indices.contains(parameter) && values.indices.contains(parameter) && before[parameter] != after[parameter] {values[parameter]=after[parameter]}
                    visible.parameters=values
                    if let oldDelay=previous[sourceIndex].importedDelay,let newDelay=source.effects[sourceIndex].importedDelay,var delay=visible.importedDelay {
                        if oldDelay.dryGain != newDelay.dryGain {delay.dryGain=newDelay.dryGain}
                        if oldDelay.wetGain != newDelay.wetGain {delay.wetGain=newDelay.wetGain}
                        visible.importedDelay=delay
                    }
                    layer.effects[slot]=visible
                }
                layer.mainStageSource=source;changed=true
            }
            if changed {
                setlist.patches[selected].layers[index]=layer
                audio.configure(index,layer)
            }
        }
    }
    private func acceptsMIDIClock(source: Int32) -> Bool {
        let primary = primarySourceID != -2 && (primarySourceID == -1 || primarySourceID == source)
        let secondary = secondarySourceID != -2 && (secondarySourceID == -1 || secondarySourceID == source)
        return primary || secondary
    }
    /// Route 24-PPQN clock and transport from the configured controller. Tempo
    /// is measured only after Start/Continue and only until Stop or disconnect,
    /// so ticks from a stopped source cannot replace the stored tempo.
    private func handleMIDIClock(_ status: UInt8, source: Int32, at now: Double, fromPacket: Bool = false) {
        guard metronomeSettings.followsMIDIClock, acceptsMIDIClock(source: source) else { return }
        switch status {
        case 0xF8:
            // Packet stamps and receipt times measure different intervals, so a
            // window that changed timing mid-run mixes them and biases the tempo.
            // Start a fresh window on the change; a source that always sends zero
            // stamps simply stays on receipt-only timing.
            if midiClockPacketTiming != fromPacket {
                midiClockPacketTiming = fromPacket
                midiClockTempo.reset(); clockTempo = nil
            }
            // A tick may only advance the run selected by its Start/Continue.
            // The other configured source may be sending clock concurrently;
            // ignoring it avoids double-advancing the click or stealing tempo.
            guard midiClockRunning, midiClockSource == source else { return }
            audio.midiClockTick(at: now)
            // Clock measurement jitters by a few thousandths of a BPM. Ignore
            // that noise: `AudioController.clock` rebuilds effect/rack timing.
            if let tempo = midiClockTempo.tick(at: now), clockTempo == nil || abs(tempo - clockTempo!) > 0.1 {
                clockTempo = tempo
                audio.clock(tempo, metronome); midiFX.updateTempo(tempo)
            }
        case 0xFA, 0xFB:
            // Keep one owner for the whole run. A second source must wait for
            // this source's Stop (or disconnect) before it can start a run.
            guard !midiClockRunning || midiClockSource == nil || midiClockSource == source else { return }
            midiClockRunning = true
            midiClockSource = source
            midiClockTempo.reset(); midiClockPacketTiming = nil; clockTempo = nil
            if status == 0xFA { audio.midiClockStart(at: now) }
            else { audio.midiClockContinue(at: now) }
        case 0xFC:
            // Only the source that owns the run may stop it.
            guard midiClockSource == source else { return }
            stopFollowingMIDIClock()
        default: break
        }
    }
    #if DEBUG
    func debugReceiveMIDIClock(_ status: UInt8, source: Int32, at time: Double) {
        handleMIDIClock(status, source: source, at: time)
    }
    #endif

    /// Routes an incoming event only to its accepted controller slot and target type.
    private func handleMIDI(_ status: UInt8, _ a: UInt8, _ b: UInt8, source: Int32, at time: Double, fromPacket: Bool = false) {
        // `time` is the driver's packet stamp for clock messages, so a delayed main-queue
        // delivery cannot stretch the interval the tempo is measured from.
        if status >= 0xF8 { handleMIDIClock(status, source: source, at: time, fromPacket: fromPacket); return }
        if status >= 0xF0 { return }
        midiActivity.toggle()
        midiLog.insert((midiSources.first(where: { $0.id == source })?.name ?? "MIDI") + String(format: " · Ch %02d · %02X · %d · %d", Int(status & 15) + 1, status & 0xf0, a, b), at: 0)
        midiLog = Array(midiLog.prefix(15))
        let channel=Int(status & 15)
        let isPrimary = MIDIControllerRules.accepts(sourceID: primarySourceID, channel: midiChannel, source: source, inputChannel: channel)
        let isSecondary = MIDIControllerRules.accepts(sourceID: secondarySourceID, channel: secondaryChannel, source: source, inputChannel: channel)
        guard isPrimary || isSecondary else { return }
        switch status & 0xf0 {
        case 0x90:
            guard isPrimary else { return }
            if b == 0 { hardwareOff(source: source, channel: channel, note: Int(a)) }
            else { hardwareOn(source: source, channel: channel, note: Int(a), velocity: MIDIControllerRules.velocity(b, minimum: velocityMinimum, maximum: velocityMaximum)) }
        case 0x80:
            guard isPrimary else { return }
            hardwareOff(source: source, channel: channel, note: Int(a))
        case 0xe0:
            guard isPrimary else { return }
            // A is the least-significant byte and B the most significant. The
            // hosted instrument keeps its own bend range; Panic and Stop recentre it.
            pitchBendSource=source
            pitchBend = MIDIPitchBend.normalized(lsb: a, msb: b)
            audio.pitchBend(pitchBend)
        case 0xb0:
            // A reserved controller keeps its fixed route. Refuse the learn before
            // the fixed-route branches below act, and before any target assignment
            // is touched; they still handle this message, so sustain, the mod wheel
            // and panic keep working while a learn is listening.
            _ = refuseReservedLearn(Int(a))
            if isPrimary && learningTarget == nil && learning == nil {
                applyImportedController(Int(a), value: b, channel: channel)
            }
            if a == 1 {
                guard isPrimary else { return }
                modWheel = Float(b)/127
            }
            else if a == 64 {
                guard isPrimary else { return }
                let pedal = PedalSource(source: source, channel: channel)
                if b >= 64 { pedalSources.insert(pedal) } else { pedalSources.remove(pedal) }
                applySustain()
            }
            else if a == 120 || a == 123 { panic() }
            else {
                let cc=Int(a), key=CCKey(source:source,channel:channel,cc:Int(a)), down=b>=64
                let rising=down && !(pressedCCs[key] ?? false); pressedCCs[key]=down
                if let target = learningTarget ?? learning.map({ MIDIControlTarget.soundLevel($0) }) {
                    guard target.valid else { learningTarget=nil; learning=nil; return }
                    let learned=MIDIControllerRules.assigning(cc,to:target,assignments:setlist.controlAssignments ?? [:],soundLevels:setlist.assignments)
                    if refuseReservedLearn(cc) { return }
                    clearMIDILearn(target,saveChanges:false)
                    mappedPedals=mappedPedals.filter{$0.cc != cc}; applySustain()
                    setlist.controlAssignments = learned.assignments.isEmpty ? nil : learned.assignments
                    setlist.assignments = learned.soundLevels
                    if let displaced=learned.displaced { message = "CC \(cc) moved from \(displaced.title) to \(target.title)." }
                    learningTarget=nil; learning=nil
                    if !target.isRisingEdge { applyMIDIControl(target,value:b,key:key,rising:rising) }
                    save()
                } else if let target=setlist.controlAssignments?[cc] { applyMIDIControl(target,value:b,key:key,rising:rising) }
                else if let index=setlist.assignments[cc] { setGain(index,Float(b)/127) }
            }
        case 0xc0:
            guard isPrimary else { return }
            if let index=setlist.patches.indices.first(where:{setlist.patches[$0].programChangeEnabled == true && setlist.patches[$0].programChangeNumber == Int(a)}) { choose(index) }
            // Missing legacy flags are unconfigured, never an implicit index mapping.
        default: break
        }
    }
    /// Remove every learned assignment, keeping the fixed modulation, sustain and
    /// panic routes so the keyboard remains usable.
    func resetMIDILearn() {
        setlist.controlAssignments = nil
        setlist.assignments = [:]
        mappedPedals.removeAll(); applySustain()
        learning = nil; learningTarget = nil
        message = "MIDI learn assignments cleared. Fixed modulation, sustain, panic and program-change routes remain."
        save()
    }
    /// Refuses a learn aimed at a fixed-route controller. The decision comes from
    /// the pure rules and happens before the target is touched, so a refused learn
    /// cannot unlearn the control it was aimed at. Returns whether it refused.
    @discardableResult
    private func refuseReservedLearn(_ cc:Int) -> Bool {
        guard let target = learningTarget ?? learning.map({ MIDIControlTarget.soundLevel($0) }),
              MIDIControlTarget.reservedCCs.contains(cc) else { return false }
        learningTarget=nil; learning=nil
        message = "CC \(cc) keeps its fixed route; choose another controller for \(target.title)."
        return true
    }
    func beginMIDILearn(_ target:MIDIControlTarget) {
        guard target.valid else { return }; learning=nil; learningTarget = learningTarget == target ? nil : target
    }
    func assignedCC(_ target:MIDIControlTarget) -> Int? {
        if case .soundLevel(let index)=target, let cc=setlist.assignments.first(where:{$0.value == index})?.key { return cc }
        return setlist.controlAssignments?.first(where:{$0.value == target})?.key
    }
    func clearMIDILearn(_ target:MIDIControlTarget, saveChanges:Bool=true) {
        var removed = Set(setlist.controlAssignments?.filter{$0.value == target}.keys.map{$0} ?? [])
        if case .soundLevel(let index)=target {
            removed.formUnion(setlist.assignments.filter{$0.value == index}.keys)
            setlist.assignments=setlist.assignments.filter{$0.value != index}
        }
        setlist.controlAssignments=setlist.controlAssignments?.filter{$0.value != target}
        mappedPedals=mappedPedals.filter{!removed.contains($0.cc)}; applySustain()
        if learningTarget == target { learningTarget=nil }
        if saveChanges { save() }
    }
    /// Applies a learned CC value to its validated performance control.
    private func applyMIDIControl(_ target:MIDIControlTarget,value:UInt8,key:CCKey,rising:Bool) {
        guard target.valid, !target.isRisingEdge || rising else { return }
        switch target {
        case .soundLevel(let index): setGain(index,Float(value)/127)
        case .master: master=Float(value)/127
        case .modulation: modWheel=Float(value)/127
        case .sustain: if value>=64 { mappedPedals.insert(key) } else { mappedPedals.remove(key) }; applySustain()
        case .tonicLevel: tonicGain = Float(value)/127
        case .tonicBrightness: tonicBrightness = Float(value)/127
        case .tonicShimmer: tonicShimmer = Float(value)/127
        case .nextPatch: if selected+1<setlist.patches.count { choose(selected+1) }
        case .previousPatch: if selected>0 { choose(selected-1) }
        case .panic: panic()
        case .snapshot(let index): if patch.snapshots.indices.contains(index) { recall(patch.snapshots[index]) }
        case .effectEnabled(let index, let slot, let kind):
            guard patch.layers.indices.contains(index), patch.layers[index].effects.indices.contains(slot),
                  patch.layers[index].effects[slot].kind == kind else { return }
            var effect = patch.layers[index].effects[slot]
            let enabled = value >= 64
            guard effect.enabled != enabled else { return }
            effect.enabled = enabled
            if setEffect(index, slot, effect, saveChanges: false) { scheduleMIDIEffectSave() }
        case .effectParameter(let index, let slot, let kind, let parameter):
            guard patch.layers.indices.contains(index), patch.layers[index].effects.indices.contains(slot) else { return }
            var effect = patch.layers[index].effects[slot]
            guard effect.kind == kind, let descriptor = effect.macroDescriptor(parameter) else { return }
            let fraction = Float(value) / 127
            let logarithmic = descriptor.unit == "Hz" && descriptor.minimum > 0 && descriptor.maximum / descriptor.minimum > 100
            var parameterValue = logarithmic
                ? descriptor.minimum * pow(descriptor.maximum / descriptor.minimum, fraction)
                : descriptor.minimum + fraction * (descriptor.maximum - descriptor.minimum)
            if descriptor.unit == "bits" || descriptor.unit == "semitones" { parameterValue = parameterValue.rounded() }
            parameterValue = min(max(parameterValue, descriptor.minimum), descriptor.maximum)
            if kind == 3, var delay = effect.importedDelay {
                let oldValue: Float?
                switch parameter {
                case 4: oldValue = delay.dryGain; delay.dryGain = parameterValue
                case 5: oldValue = delay.wetGain; delay.wetGain = parameterValue
                case 26: oldValue = delay.lowCut; delay.lowCut = parameterValue
                case 27: oldValue = delay.highCut; delay.highCut = parameterValue
                default: oldValue = nil
                }
                if [4, 5, 26, 27].contains(parameter) {
                    guard oldValue != parameterValue else { return }
                    effect.importedDelay = delay
                    if setEffect(index, slot, effect, saveChanges: false) { scheduleMIDIEffectSave() }
                    return
                }
            }
            var values = effect.values
            guard values.indices.contains(parameter), values[parameter] != parameterValue else { return }
            values[parameter] = parameterValue
            effect.parameters = values
            if setEffect(index, slot, effect, saveChanges: false) { scheduleMIDIEffectSave() }
        }
    }
    private var configuredPrograms: [Int:MIDIProgram] = [:]
    /// Recompute lookahead eligibility from the live rack. Only call once the
    /// instrument assignment has settled: a completed commit, a finished
    /// activation install, or a drained activation. Reading it mid-configuration
    /// answers for the outgoing instrument.
    private func refreshLookaheadChannels() {
        midiFX.setLookaheadChannels(Set(patch.layers.indices.filter { audio.canScheduleMIDI(channel: $0) }))
    }
    private func configureMIDI(_ index: Int, _ layer: Layer) {
        var program = layer.midiProgram ?? MIDIProgram()
        if layer.midiProgram == nil && layer.octaveEffect { program.kind = .easyChord; program.chordIntervals = [0,12] }
        if !layer.midiEffectEnabled { program.kind = .bypass }
        if configuredPrograms[index] != program.validated {
            audio.panic(channel:index)
            if let d=layer.midiDestinationID { sendMIDI(d,0xb0|UInt8(layer.midiOutputChannel),64,0);sendMIDI(d,0xb0|UInt8(layer.midiOutputChannel),123,0) }
            configuredPrograms[index]=program.validated
        }
        midiFX.configure(channel: index, program: program, tempo: performedTempo)
        refreshLookaheadChannels()
        if let d = layer.midiDestinationID {
            sendMIDI(d, 0xb0 | UInt8(layer.midiOutputChannel), 7, UInt8(Int(effectiveMIDIGain(index,layer)*127)))
            sendMIDI(d, 0xb0 | UInt8(layer.midiOutputChannel), 10, UInt8(max(0,min(127,Int((layer.pan+1)*63.5)))))
        }
    }
    #if DEBUG
    var debugSendMIDI:((Int32,UInt8,UInt8,UInt8)->Void)?
    #endif
    private func sendMIDI(_ destination: Int32, _ status: UInt8, _ a: UInt8, _ b: UInt8) {
        #if DEBUG
        if let observer=debugSendMIDI {observer(destination,status,a,b);return}
        #endif
        do { try midiOutput?.send(destinationID: destination, status: status, data1: a, data2: b) }
        catch { message = error.localizedDescription }
    }
    private struct PluginInterfaceRequest {
        var patchID:UUID
        var layerID:UUID
        var index:Int
        var sound:ExternalSound
    }
    private var pluginInterfaceRequest:PluginInterfaceRequest?
    @Published var pluginInterfaceReady = UUID()
    /// Called only after committing a library selection, never during audition.
    func requestPluginInterface(_ index:Int) {
        pluginInterfaceRequest=nil
        if pendingLayerCommits[index] != nil {
            pendingLayerCommits[index]?.openEditor = true
            return
        }
        guard !patchLock,patch.layers.indices.contains(index),
              let sound=patch.layers[index].external,sound.kind == .audioUnit else{return}
        pluginInterfaceRequest=PluginInterfaceRequest(patchID:patch.id,layerID:patch.layers[index].id,index:index,sound:sound)
    }
    /// Consume once after the library sheet dismisses. Never open a replacement.
    func takePluginInterfaceRequest()->Int? {
        guard let request=pluginInterfaceRequest else{return nil}
        pluginInterfaceRequest=nil
        guard !patchLock,patch.id==request.patchID,patch.layers.indices.contains(request.index),
              patch.layers[request.index].id==request.layerID,
              patch.layers[request.index].external==request.sound else{return nil}
        return request.index
    }
    /// Keep Audio Unit edits made in the instrument interface. The channel editor
    /// runs inside an audition, so `capturePluginStates` deliberately skips this
    /// layer and `endAudition` would otherwise restore the pre-edit state.
    /// Explicit editor retry: retain authored settings and reject installation
    /// if the selected patch/layer changes before the backend returns.
    @discardableResult
    func retryPluginInterfaceLoad(_ index: Int) -> Bool {
        guard started && audio.running, !patchLoading else {
            message = "Start audio and wait for the patch to finish loading before retrying this instrument."
            return false
        }
        guard patch.layers.indices.contains(index) else { return false }
        let layer = patch.layers[index], patchID = patch.id
        guard layer.external?.kind == .audioUnit else { return false }
        if audio.loadedUnit(channel: index, sound: layer.external) != nil { return true }
        return audio.configure(index, layer, shouldInstall: { [weak self] in
            guard let self else { return false }
            return self.started && self.patch.id == patchID &&
                self.patch.layers.indices.contains(index) && self.patch.layers[index] == layer
        })
    }
    func finishPluginInterface(_ index: Int) {
        guard patch.layers.indices.contains(index), patch.layers[index].external?.kind == .audioUnit,
              audio.loadedUnit(channel:index,sound:patch.layers[index].external) != nil else { return }
        do {
            if let state = try audio.pluginStateData(channel:index,sound:patch.layers[index].external) {
                audition?.pluginState = state
                setlist.patches[selected].layers[index].pluginState = state
            }
        } catch { message = "Could not capture plug-in state: \(error.localizedDescription)" }
        save()
    }
    func capturePluginStates() {
        for (i,l) in patch.layers.enumerated() where l.external?.kind == .audioUnit {
            if audition?.patchID == patch.id && audition?.index == i { continue }
            // A plug-in that is not installed or failed to load has no live state; keep
            // the state the layer already carries instead of erasing it to nothing.
            do { if let state = try audio.pluginStateData(channel:i,sound:l.external) {setlist.patches[selected].layers[i].pluginState = state} }
            catch { message = "Could not capture plug-in state: \(error.localizedDescription)" }
        }
    }
    enum AutomaticSource {
        case ableton, mainStage, nord, custom

        static func detect(_ url: URL) -> Self {
            let ext = url.pathExtension.lowercased()
            if ["alp", "als", "adg", "adv"].contains(ext) { return .ableton }
            if ["concert", "patch", "cst"].contains(ext) { return .mainStage }
            if ["uwknord", "npno", "nsmp", "nsmp3", "nsmp4", "ns4p", "ns4n", "ns4o", "ns4y", "ns4pbundle"].contains(ext) { return .nord }
            return .custom
        }
    }

    @Published private(set) var automaticImportInProgress = false
    @Published private var importTaskGroups = 0
    var isImportingSources: Bool { automaticImportInProgress || libraryImportBusy || importTaskGroups > 0 }

    private func waitForImportStep(allowingGroups groups: Int? = nil) async {
        while libraryImportBusy || groups.map({ importTaskGroups > $0 }) == true {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func importSelectedSources(_ urls: [URL], as selectedSource: AutomaticSource? = nil) {
        guard !isImportingSources, !urls.isEmpty else { return }
        automaticImportInProgress = true
        libraryImportCancelRequested = false
        libraryImportProgress = "Starting import…"
        Task { @MainActor in
            defer { automaticImportInProgress = false }
            let patchesBefore = setlist.patches.count
            let soundsBefore = librarySounds.count
            var details: [String] = []
            // Install local dependencies before opening programs that reference them.
            let sounds = Set(["npno", "nsmp", "nsmp3", "nsmp4"])
            let ordered = urls.filter { sounds.contains($0.pathExtension.lowercased()) }
                + urls.filter { !sounds.contains($0.pathExtension.lowercased()) }
            for url in ordered {
                guard !libraryImportCancelRequested else { break }
                let access = url.startAccessingSecurityScopedResource()
                let ext = url.pathExtension.lowercased()
                libraryImportProgress = nil
                message = nil
                switch selectedSource ?? AutomaticSource.detect(url) {
                case .ableton:
                    if ext == "alp" { inspectAbletonPack(url, createPatch: true) }
                    else if ["als", "adg", "adv"].contains(ext) {
                        prepareAbletonSources(url, samples: AbletonImport.projectSampleRoot(for: url), createPatch: true)
                    } else { libraryImportProgress = "Choose an Ableton Live Set, instrument preset, rack or pack." }
                case .mainStage:
                    if ["concert", "patch", "cst"].contains(ext) { importMainStageAutomatically(url, createPatch: true) }
                    else if ["exs", "aupreset"].contains(ext) {
                        _ = importLibrarySound(url, sampleRoot: url.deletingLastPathComponent())
                    } else { libraryImportProgress = "Choose a MainStage concert, patch, channel strip or sampler instrument." }
                case .nord:
                    if !importNordFile(url) { libraryImportProgress = "This Nord file type is unavailable for conversion." }
                case .custom:
                    if ext == "stagekeyspack" { importLibraryBackup(url) }
                    else if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { importSamplerLibrary(url) }
                    else if ["exs", "aupreset"].contains(ext) {
                        _ = importLibrarySound(url, sampleRoot: url.deletingLastPathComponent())
                    } else { importLibrarySounds([url]) }
                }
                await waitForImportStep(allowingGroups: 0)
                if access { url.stopAccessingSecurityScopedResource() }
                if let outcome = message ?? libraryImportProgress {
                    details.append(url.lastPathComponent + " · " + outcome)
                }
                message = nil
            }
            let summary = libraryImportCancelRequested ? "Import cancelled." :
                "Added \(setlist.patches.count - patchesBefore) patches and \(librarySounds.count - soundsBefore) sounds."
            libraryImportProgress = ([summary] + details).joined(separator: "\n")
        }
    }

    func discardNordImport() {
        if nordInspecting {nordImportCancellation?.cancel();libraryImportCancelRequested=true}
        nordImportPreview=nil;nordImportBytes=nil;nordBundlePreview=nil;nordBundleURL=nil
    }
    /// Shared by the sound picker, show picker, file open and drag-and-drop.
    @discardableResult
    func importNordFile(_ url: URL, bundleAssets: [String: String] = [:]) -> Bool {
        switch url.pathExtension.lowercased() {
        case "npno": inspectNordSound(url, convert: true)
        case "uwknord":
            #if os(macOS)
            if let decoder = LocalNordProgramDecoder.executable { decodeNordProgram(url, using: decoder, bundleAssets: bundleAssets) }
            else { inspectNordProgram(url, automaticEffects: true, createPatch: true) }
            #else
            inspectNordProgram(url, automaticEffects: true, createPatch: true)
            #endif
        case "ns4pbundle": inspectNordBundle(url, convert: true)
        case "ns4p", "ns4n", "ns4o", "ns4y":
            #if os(macOS)
            if let decoder = LocalNordProgramDecoder.executable {
                decodeNordProgram(url, using: decoder, bundleAssets: bundleAssets)
                return true
            }
            #endif
            message = "This is a Nord Stage 4 binary program or preset. Decode it with the local OpenNord tool (Tools/decode-nord-program.py), then import the resulting .uwknord report."
        case "nsmp", "nsmp3", "nsmp4":
            #if os(macOS)
            if let decoder = LocalNordProgramDecoder.executable {
                importNordSample(url, using: decoder)
                return true
            }
            #endif
            message = "This Nord sample needs the configured local OpenNord decoder on macOS."
        case let ext where ext.hasPrefix("ns") && (ext.hasSuffix("p") || ext.hasSuffix("pbundle")):
            message = "Worship Keys cannot decode this Nord program format (.\(ext))."
        default: return false
        }
        return true
    }

    func inspectNordSound(_ url:URL,convert:Bool=false) {
        guard !libraryImportBusy else{return}
        discardNordImport()
        inspectNordCandidate(url,convert:convert) { cancellation in
            let bytes=try NordPiano.read(url)
            if cancellation.requested {throw CancellationError()}
            return (bytes,try NordNative.preview(bytes))
        }
    }
    private func refreshArchivedImportNames() {
        guard !sessionRecoveryRequired else{return}
        let base=saveURL.deletingLastPathComponent();var budget=128_000_000,cache:[String:[String:String]]=[:]
        for index in setlist.patches.indices {
            guard let document=setlist.patches[index].deconstruction,document.sources.contains(where:{source in
                source.role == .instrument && ImportedSoundNames.roleLabel(source.name) && !(source.components?.contains{$0.parameters["displayNameIsSourceSound"]=="true"} ?? false)
            }) else{continue}
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
            guard let bytes=try? encoder.encode(document.sourceFiles) else{continue}
            let key=document.sourceArchiveID+"/"+document.format+"/"+AssetDigest.sha256(bytes)
            let names:[String:String]
            if let saved=cache[key] {names=saved}
            else {
                if let restored=try? ImportedSoundNames.archived(document,base:base,remaining:&budget) {names=restored}
                else if document.format.hasPrefix("MainStage") {
                    names=Dictionary(uniqueKeysWithValues:document.sources.compactMap{source in
                        guard source.role == .instrument,URL(fileURLWithPath:source.file).pathExtension.lowercased()=="cst",!source.file.hasPrefix("scope-"),let name=ImportedSoundNames.file(source.file) else{return nil}
                        return (source.id,name)
                    })
                } else {names=[:]}
                cache[key]=names
            }
            ImportedSoundNames.refresh(&setlist.patches[index],knownNames:names)
        }
    }
    private func refreshImportedLibraryNames() {
        guard !sessionRecoveryRequired,!libraryRecoveryRequired else{return}
        var candidates:[String:Set<String>]=[:]
        for patch in setlist.patches {
            for source in patch.deconstruction?.sources ?? [] where source.role == .instrument {
                guard let id=source.destinationLayerID,let layer=patch.layers.first(where:{$0.id==id}),layer.name==source.name,
                      !ImportedSoundNames.roleLabel(source.name),let file=layer.external?.fileName else{continue}
                candidates[file,default:[]].insert(source.name)
            }
        }
        let original=librarySounds
        var updated=original,budget=128_000_000,cache:[String:String]=[:]
        for index in updated.indices where ImportedSoundNames.roleLabel(updated[index].name) {
            let entry=updated[index]
            guard ["ableton-source-","mainstage-channel-","nord-"].contains(where:{entry.id.hasPrefix($0)}),entry.layer==nil || entry.layer?.name==entry.name else{continue}
            let matched=entry.sound?.fileName.flatMap{candidates[$0]}.flatMap{$0.count==1 ? $0.first:nil}
            var name=matched ?? ImportedSoundNames.authored([entry.sound?.name])
            if name==nil,(entry.id.hasPrefix("ableton-source-") || entry.id.hasPrefix("mainstage-channel-")) {
                let key=(entry.sourceArchiveID ?? "")+"/"+entry.id+"/"+entry.name
                if let saved=cache[key] {name=saved.isEmpty ? nil:saved}
                else {
                    if entry.id.hasPrefix("ableton-source-") {name=(try? ImportedSoundNames.unusedAbleton(entry,base:saveURL.deletingLastPathComponent(),remaining:&budget)) ?? nil}
                    else {name=(try? ImportedSoundNames.unusedMainStage(entry,base:saveURL.deletingLastPathComponent(),remaining:&budget)) ?? nil}
                    cache[key]=name ?? ""
                }
            }
            guard let name,name != entry.name else{continue}
            updated[index].name=name
            if updated[index].layer?.name==entry.name {updated[index].layer!.name=name}
        }
        guard updated != original else{return}
        do {try SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json")).commitImport(updated,replacing:original);librarySounds=updated}
        catch {message="Imported sound names could not be updated; existing library retained. "+error.localizedDescription}
    }
    func inspectAbletonPack(_ source:URL,createPatch:Bool=false) {
        guard !libraryImportBusy else{return}
        if let old=abletonPackPreview {try? FileManager.default.removeItem(at:old.root)}
        abletonPackPreview=nil;abletonDeconstruction=nil;abletonReviewedEntries=[]
        libraryImportBusy=true;libraryImportCancelRequested=false;libraryImportProgress="Reading Ableton pack alternatives…"
        Task { @MainActor in
            let access=source.startAccessingSecurityScopedResource();defer{if access{source.stopAccessingSecurityScopedResource()};libraryImportBusy=false}
            do {
                let root=FileManager.default.temporaryDirectory.appendingPathComponent("uwk-ableton-pack-"+UUID().uuidString)
                let draft=try await AbletonPack.stage(source,to:root,cancelled:{self.libraryImportCancelRequested})
                if libraryImportCancelRequested {try? FileManager.default.removeItem(at:draft.root);throw CancellationError()}
                abletonPackPreview=draft
                let candidates = draft.inventory.choices.filter(\.selectable)
                if createPatch {
                    importTaskGroups += 1
                    defer { importTaskGroups -= 1 }
                    let before = setlist.patches.count
                    var issues = draft.inventory.choices.compactMap { member in member.issue.map { member.name + " · " + $0 } }
                    for member in candidates {
                        guard !libraryImportCancelRequested, setlist.patches.count < 128 else { break }
                        let count = setlist.patches.count
                        libraryImportBusy = false
                        let groups = importTaskGroups
                        prepareAbletonPack(member.id, createPatch: true)
                        await waitForImportStep(allowingGroups: groups)
                        if count == setlist.patches.count { issues.append(member.name + " · " + (message ?? libraryImportProgress ?? "Could not import this Ableton preset.")) }
                        message = nil
                    }
                    libraryImportProgress = (["Added \(setlist.patches.count - before) Ableton patches from this pack."] + issues).joined(separator: "\n")
                    try? FileManager.default.removeItem(at: draft.root)
                    abletonPackPreview = nil
                } else {
                    libraryImportProgress = "Choose a contained preset or set."
                }
            } catch {libraryImportProgress=libraryImportCancelRequested ? "Pack inspection cancelled; current performance retained.":error.localizedDescription}
        }
    }
    func discardAbletonPack() {
        guard !libraryImportBusy else{return}
        if let old=abletonPackPreview {try? FileManager.default.removeItem(at:old.root)}
        abletonPackPreview=nil
    }
    func prepareAbletonPack(_ memberID:String,createPatch:Bool=false) {
        guard let draft=abletonPackPreview,!libraryImportBusy,draft.inventory.choices.contains(where:{$0.id==memberID && $0.selectable}) else{return}
        prepareAbletonSources(draft.original,samples:draft.root,pack:draft,memberID:memberID,createPatch:createPatch)
    }
    func prepareAbletonSources(_ sourceURL:URL,samples:URL,pack:AbletonPack.Draft?=nil,memberID:String?=nil,createPatch:Bool=false) {
        guard !libraryImportBusy,let rack=audio.externalRack else{return}
        libraryImportBusy=true;libraryImportCancelRequested=false;abletonDeconstruction=nil;abletonReviewedEntries=[]
        libraryImportProgress="Preparing independent Ableton sources…"
        importTaskGroups += 1
        Task { @MainActor in
            let sourceAccess=sourceURL.startAccessingSecurityScopedResource(),sampleAccess=samples.startAccessingSecurityScopedResource()
            var owned:[URL]=[],ownedArchive:URL?,selectionRoot:URL?,committed=false
            defer {
                if let selectionRoot {try? FileManager.default.removeItem(at:selectionRoot)}
                if !committed {for file in owned{try? FileManager.default.removeItem(at:file)};if let archive=ownedArchive{try? FileManager.default.removeItem(at:archive)}}
                if sourceAccess{sourceURL.stopAccessingSecurityScopedResource()};if sampleAccess{samples.stopAccessingSecurityScopedResource()}
                libraryImportBusy=false
                importTaskGroups -= 1
            }
            do {
                let selection:AbletonPack.Selection?
                if let pack,let memberID {
                    let root=FileManager.default.temporaryDirectory.appendingPathComponent("uwk-ableton-selection-"+UUID().uuidString)
                    let selected=try await AbletonPack.select(memberID,from:pack,to:root,cancelled:{self.libraryImportCancelRequested})
                    selectionRoot=root;selection=selected
                } else {selection=nil}
                let report:AbletonImport.Report
                if let selection {report=selection.report}
                else {report=try AbletonImport.inspect(RecoverableSessionFile.read(sourceURL,limit:16_000_000),name:LibraryBulkImport.displayName(sourceURL))}
                let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
                let original=try library.read(),ids=Set(report.sources.map{"ableton-source-"+$0.id})
                let existing=original.filter{ids.contains($0.id)}
                guard existing.allSatisfy({$0.sound?.kind == .samplerPreset && $0.sound.map{rack.contentIssue(for:$0)==nil} == true}) else {
                    throw AbletonImport.Failure(detail:"An existing imported instrument is unavailable or no longer a sampler. Repair it before reusing this source; existing data was retained.")
                }
                let base=saveURL.deletingLastPathComponent().appendingPathComponent("Ableton Sources",isDirectory:true)
                var reusable:String?
                for id in existing.compactMap(\.sourceArchiveID) where UUID(uuidString:id) != nil {
                    let directory=base.appendingPathComponent(id)
                    if let selection {
                        do {try await AbletonPack.verifyArchive(selection.sourceFiles,at:directory,cancelled:{self.libraryImportCancelRequested});reusable=id;break}
                        catch is CancellationError {throw CancellationError()} catch {continue}
                    } else if (try? RecoverableSessionFile.read(directory.appendingPathComponent(report.archiveFile),limit:16_000_000)).map({AssetDigest.sha256($0)})==report.hash {reusable=id;break}
                }
                let archiveID=reusable ?? UUID().uuidString,archive=base.appendingPathComponent(archiveID,isDirectory:true)
                var candidate=try await AbletonImport.prepare(report,sampleRoot:samples,library:rack.libraryURL,archiveID:archiveID,existing:existing,resolvedSamples:selection?.resolution,cancelled:{self.libraryImportCancelRequested})
                owned=candidate.assets;try checkLibraryImportCancellation()
                if let selection {
                    if reusable==nil {try await AbletonPack.retain(selection,from:pack!,to:archive,cancelled:{self.libraryImportCancelRequested});ownedArchive=archive}
                    candidate.plan.document.sourceFiles=selection.sourceFiles
                    candidate.plan.document.format="Ableton pack selective"
                    candidate.plan.document.findings=candidate.plan.document.findings.map{$0.replacingOccurrences(of:"ALP extraction is a separate workflow.",with:"Selected pack member and audio mappings are recorded in the pack manifest.")}
                    candidate.plan.document.findings.append("Selected alternative: "+selection.manifest.memberName+". Complete original pack retained; other presets are alternatives, not layered sources. Unique pack audio members are resolved by name; the manifest records original and verified derived audio hashes. Missing or ambiguous members remain unresolved.")
                    guard candidate.plan.document.valid else{throw AbletonPack.Failure(detail:"Invalid reviewed pack report.")}
                } else if reusable==nil {try AbletonImport.retain(report,to:archive);ownedArchive=archive}
                var entries=original
                for source in candidate.plan.document.sources where source.role == .instrument {
                    guard let layer=candidate.plan.preparedLayers[source.id],let sound=layer.external else{continue}
                    let id="ableton-source-"+source.id
                    if let index=entries.firstIndex(where:{$0.id==id}) {
                        entries[index].sourceArchiveID=archiveID
                        if ImportedSoundNames.roleLabel(entries[index].name) {
                            let old=entries[index].name;entries[index].name=layer.name
                            if entries[index].layer?.name==old {entries[index].layer!.name=layer.name}
                        }
                    }
                    else {entries.append(LibrarySound(id:id,name:source.name,collection:"Ableton Instruments",sound:sound,layer:layer,sourceArchiveID:archiveID,conversionNotes:source.findings))}
                }
                try checkLibraryImportCancellation()
                #if DEBUG
                try debugAbletonBeforeCommit?()
                #endif
                try checkLibraryImportCancellation()
                if entries != original {try library.commitImport(entries,replacing:original)}
                else if try library.read() != original {throw AbletonImport.Failure(detail:"The library changed during preparation; no reviewed state was published.")}
                committed=true;librarySounds=entries;refreshLibraryContent()
                abletonReviewedEntries=entries.filter{ids.contains($0.id)};abletonDeconstruction=candidate.plan
                let ready=candidate.plan.document.sources.filter{$0.status == .translated}.count
                libraryImportProgress="Prepared \(ready) playable instruments; unresolved sources remain visible. Review independent strips before creating a patch."
                if createPatch {
                    libraryImportBusy = false
                    assembleAbletonStrips(showConfirmation: false)
                    if selection != nil { await waitForImportStep() }
                }
            } catch {
                libraryImportProgress=libraryImportCancelRequested ? "Ableton preparation cancelled; existing library and performance retained.":error.localizedDescription
            }
        }
    }
    private func sharedHallReviewPlan(_ source:ImportReviewSource)->PerformanceDeconstruction.Plan? {
        switch source {
        case .mainStage:return mainStageDeconstruction
        case .ableton:return abletonDeconstruction
        case .nord:return nordProgramPreview?.plan
        }
    }
    private func publishSharedHallReview(_ plan:PerformanceDeconstruction.Plan,source:ImportReviewSource) {
        switch source {
        case .mainStage:mainStageDeconstruction=plan
        case .ableton:abletonDeconstruction=plan
        case .nord:
            guard var preview=nordProgramPreview else{return}
            preview.plan=plan;nordProgramPreview=preview
        }
    }
    func reviewImportedSharedGraph(source:ImportReviewSource,components:[String:Set<String>],inputs:[PerformanceDeconstruction.SharedGraphBinding.Input],acknowledged:Bool) {
        guard !patchLock,!libraryImportBusy else{return}
        do {
            guard let plan=sharedHallReviewPlan(source) else{return}
            publishSharedHallReview(try plan.reviewingSharedGraph(components:components,inputs:inputs,acknowledgedApproximation:acknowledged),source:source)
        } catch {message=error.localizedDescription}
    }
    func removeImportedSharedGraphReview(source:ImportReviewSource) {
        guard !patchLock,!libraryImportBusy else{return}
        do {
            guard let plan=sharedHallReviewPlan(source) else{return}
            publishSharedHallReview(try plan.removingSharedGraphReview(),source:source)
        } catch {message=error.localizedDescription}
    }
    func reviewImportedSharedHall(source:ImportReviewSource,sourceBusID:String,sends:[String:Float],acknowledged:Bool) {
        guard !patchLock,!libraryImportBusy else{return}
        do {
            guard let plan=sharedHallReviewPlan(source) else{return}
            let reviewed=try plan.reviewingSharedHall(sourceBusID:sourceBusID,sends:sends,acknowledgedApproximation:acknowledged)
            publishSharedHallReview(reviewed,source:source)
        } catch {message=error.localizedDescription}
    }
    func removeImportedSharedHallReview(source:ImportReviewSource) {
        guard !patchLock,!libraryImportBusy else{return}
        do {
            guard let plan=sharedHallReviewPlan(source) else{return}
            publishSharedHallReview(try plan.removingSharedHallReview(),source:source)
        } catch {message=error.localizedDescription}
    }
    func assembleAbletonStrips(including selection:Set<String>?=nil,showConfirmation:Bool=true) {
        guard !patchLock,!libraryImportBusy,setlist.patches.count<128,let plan=abletonDeconstruction else{return}
        if plan.document.sourceFiles["source.alp"] != nil {
            libraryImportBusy=true;libraryImportCancelRequested=false;libraryImportProgress="Verifying retained Ableton pack…"
            Task { @MainActor in
                defer{libraryImportBusy=false}
                do {
                    let root=saveURL.deletingLastPathComponent().appendingPathComponent("Ableton Sources/"+plan.document.sourceArchiveID)
                    try await AbletonPack.verifyArchive(plan.document.sourceFiles,at:root,cancelled:{self.libraryImportCancelRequested})
                    guard abletonDeconstruction?.document==plan.document else{throw AbletonPack.Failure(detail:"Reviewed sources changed. Prepare and review again.")}
                    try checkLibraryImportCancellation()
                    finishAbletonStrips(plan,including:selection,showConfirmation:showConfirmation)
                } catch {message=error.localizedDescription;libraryImportProgress=error.localizedDescription}
            }
        } else {finishAbletonStrips(plan,including:selection,showConfirmation:showConfirmation)}
    }
    private func finishAbletonStrips(_ plan:PerformanceDeconstruction.Plan,including selection:Set<String>?,showConfirmation:Bool) {
        guard !patchLock,setlist.patches.count<128,let rack=audio.externalRack else{return}
        do {
            let current=try SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json")).read()
            guard abletonReviewedEntries.allSatisfy({entry in current.first{$0.id==entry.id}==entry && entry.sound.map{rack.contentIssue(for:$0)==nil}==true}) else {
                abletonDeconstruction=nil;throw AbletonImport.Failure(detail:"An imported library instrument changed. Prepare the source again and review the updated strips before creating a patch.")
            }
            let sourceFile=plan.document.sourceFiles["source.als"]==nil ? "source.adg":"source.als"
            let archive=saveURL.deletingLastPathComponent().appendingPathComponent("Ableton Sources/"+plan.document.sourceArchiveID+"/"+sourceFile)
            guard AssetDigest.sha256(try RecoverableSessionFile.read(archive,limit:16_000_000))==plan.document.sourceFiles[sourceFile] else{throw AbletonImport.Failure(detail:"The retained source changed. No patch was created.")}
            guard !sessionRecoveryRequired,!settingsRecoveryRequired else{throw AbletonImport.Failure(detail:"Recover the saved session/settings before adding a patch; prepared library instruments are retained.")}
            if let id=currentSetlistID {_ = try localSetlistLibrary().load(id:id)}
            let instruments = plan.document.sources.filter { $0.role == .instrument }
            let candidates: [Patch]
            if !showConfirmation, selection == nil, instruments.count > 15 {
                candidates = try stride(from: 0, to: instruments.count, by: 15).enumerated().map { part, start in
                    let ids = Set(instruments[start..<min(start + 15, instruments.count)].map(\.id))
                    var patch = try plan.assemble(including: ids)
                    patch.name = String(plan.document.name.prefix(175)) + " · Part \(part + 1)"
                    patch.conversionNotes = (patch.conversionNotes ?? []) +
                        ["The Live Set exceeds the 15-strip limit. Its instruments are divided into separate patches in source order."]
                    return patch
                }
            } else { candidates = [try plan.assemble(including: selection)] }
            var proposed = setlist
            proposed.patches.append(contentsOf: candidates)
            try proposed.validate()
            message = nil
            setlist = proposed
            if showConfirmation || (!automaticImportInProgress && candidates[0].layers.contains(where: \.loaded)) {
                choose(setlist.patches.count - candidates.count)
            }
            save()
            abletonDeconstruction=nil;abletonReviewedEntries=[]
            libraryImportProgress = candidates.count == 1
                ? "Added Ableton patch. Compatibility details are available in Patch Settings."
                : "Added \(candidates.count) Ableton patches because the set exceeds 15 instrument strips."
            if showConfirmation && message==nil {message="Created independent Ableton strips. Review the retained source report for missing instruments and untranslated behavior."}
        } catch {message=error.localizedDescription}
    }
    #if os(macOS)
    private func importNordSample(_ url: URL, using decoder: URL) {
        guard !libraryImportBusy, let rack = audio.externalRack else { return }
        let destination = rack.libraryURL
        libraryImportBusy = true
        libraryImportCancelRequested = false
        let cancellation = NordNative.Cancellation()
        nordImportCancellation = cancellation
        libraryImportProgress = "Decoding Nord sample zones…"
        Task { @MainActor in
            let access = url.startAccessingSecurityScopedResource()
            var prepared: NordNative.Prepared?
            var committed = false
            defer {
                if access { url.stopAccessingSecurityScopedResource() }
                if !committed, let prepared {
                    for asset in prepared.assets { try? FileManager.default.removeItem(at: asset) }
                }
                libraryImportBusy = false
                nordImportCancellation = nil
            }
            do {
                let library = SoundLibrary(url: saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
                let original = try library.read()
                let template = try NordNative.template()
                let (candidate, notes) = try await Task.detached {
                    try LocalNordProgramDecoder.decodeSample(url, using: decoder, destination: destination,
                        template: template, cancelled: { cancellation.requested })
                }.value
                prepared = candidate
                try checkLibraryImportCancellation()
                guard !original.contains(where: { $0.id == candidate.identity }) else {
                    libraryImportProgress = "This Nord sample is already in My Sounds."
                    return
                }
                try commitNordSound(candidate, notes: notes, library: library, original: original, destination: destination)
                committed = true
                libraryImportProgress = "Added " + candidate.sound.name + " to My Sounds."
            } catch {
                libraryImportProgress = "Nord sample import failed: " + error.localizedDescription
            }
        }
    }

    private func decodeNordProgram(_ url: URL, using decoder: URL, bundleAssets: [String: String]) {
        guard !libraryImportBusy else { return }
        libraryImportBusy = true
        libraryImportCancelRequested = false
        libraryImportProgress = "Decoding Nord Stage 4 program…"
        importTaskGroups += 1
        nordProgramPreview = nil
        nordInspecting = true
        let cancellation = NordNative.Cancellation()
        nordImportCancellation = cancellation
        Task { @MainActor in
            let access = url.startAccessingSecurityScopedResource()
            defer {
                if access { url.stopAccessingSecurityScopedResource() }
                importTaskGroups -= 1
                libraryImportBusy = false
                nordInspecting = false
                nordImportCancellation = nil
            }
            do {
                let data = try await Task.detached {
                    if url.pathExtension.lowercased() == "uwknord" { return try NordProgram.read(url) }
                    return try LocalNordProgramDecoder.decode(url, using: decoder, cancelled: { cancellation.requested })
                }.value
                try checkLibraryImportCancellation()
                let (matches, issues) = try await downloadNordDependencies(data, source: url, bundleAssets: bundleAssets, cancellation: cancellation)
                try checkLibraryImportCancellation()
                libraryImportBusy = false
                try prepareNordProgram(data, automaticEffects: true, createPatch: true, factoryMatches: matches)
                if !issues.isEmpty {
                    libraryImportProgress = ([libraryImportProgress ?? "Nord import finished."] + issues).joined(separator: "\n")
                }
            } catch {
                libraryImportProgress = error is CancellationError ? "Nord import cancelled." : error.localizedDescription
            }
        }
    }
    private var installedNordFactoryFiles: [String: String] = [:]

    private func downloadNordDependencies(_ data: Data, source: URL, bundleAssets: [String: String], cancellation: NordNative.Cancellation) async throws -> ([String: String], [String]) {
        let preview = try NordProgram.preview(data, archiveID: UUID().uuidString)
        let references = Set(preview.plan.document.sources.flatMap(\.sampleReferences))
        var matches: [String: String] = [:]
        for reference in references {
            if let id = NordProgram.matchBundleAsset(reference: reference, installed: bundleAssets) { matches[reference] = id }
        }
        var issues: [String] = []
        let hints = (try? NordProgram.factoryDependencies(in: data)) ?? []
        for hint in hints {
            try checkLibraryImportCancellation()
            let piano = hint.filename.lowercased().hasSuffix(".npno")
            let prefix = piano ? "Nord piano model " : "Nord sample "
            let exact = references.filter { matches[$0] == nil && $0.hasPrefix(prefix) && $0.hasSuffix(" · " + hint.name) }
            guard !exact.isEmpty else { continue }
            let candidates = librarySounds.filter { entry in
                (entry.id == installedNordFactoryFiles[hint.filename] ||
                 (entry.id.hasPrefix("nord-") && entry.id.hasPrefix("nord-sample-") != piano && entry.sound?.name == hint.name)) &&
                    libraryContentIssues[entry.id] == nil
            }
            if candidates.count == 1, let entry = candidates.first {
                for reference in exact { matches[reference] = entry.id }
                continue
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("uwk-nord-download-" + UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: folder) }
                let downloaded = folder.appendingPathComponent(hint.filename)
                let sibling = source.deletingLastPathComponent().appendingPathComponent(hint.filename)
                let local = (try? sibling.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map {
                    $0.isRegularFile == true && $0.isSymbolicLink != true
                } == true
                if !local {
                    libraryImportProgress = "Downloading " + hint.name + " from Nord…"
                    try await NordFactoryDownload.fetch(hint.filename, to: downloaded, cancellation: cancellation)
                }
                let file = local ? sibling : downloaded
                let hash = try await Task.detached { try AssetDigest.sha256(file) }.value
                try checkLibraryImportCancellation()
                let id = (piano ? "nord-" : "nord-sample-") + hash
                if !librarySounds.contains(where: { $0.id == id }) {
                    libraryImportBusy = false
                    let groups = importTaskGroups
                    _ = importNordFile(file)
                    await waitForImportStep(allowingGroups: groups)
                    libraryImportBusy = true
                    // Child conversion owns its cancellation token while busy.
                    nordImportCancellation = cancellation
                }
                try checkLibraryImportCancellation()
                guard librarySounds.contains(where: { $0.id == id }), libraryContentIssues[id] == nil else {
                    throw NordBundle.Failure(reason: libraryImportProgress ?? "The downloaded sound could not be converted.")
                }
                installedNordFactoryFiles[hint.filename] = id
                for reference in exact { matches[reference] = id }
            } catch {
                try checkLibraryImportCancellation()
                issues.append(hint.name + " · " + error.localizedDescription)
            }
        }
        return (matches, issues)
    }
    #endif

    func inspectNordProgram(_ url:URL,automaticEffects:Bool=false,createPatch:Bool=false) {
        guard !libraryImportBusy else{return}
        let access=url.startAccessingSecurityScopedResource()
        defer {if access{url.stopAccessingSecurityScopedResource()}}
        do { try prepareNordProgram(NordProgram.read(url), automaticEffects: automaticEffects, createPatch: createPatch) }
        catch { nordProgramPreview = nil; nordProgramReplacements = [:]; nordProgramEffects = [:]; message = error.localizedDescription }
    }

    private func prepareNordProgram(_ bytes: Data, automaticEffects: Bool, createPatch: Bool, factoryMatches: [String: String] = [:]) throws {
        let archiveID = UUID().uuidString
        let initial = try NordProgram.preview(bytes, archiveID: archiveID)
        var effects: [String: Set<String>] = [:]
        if automaticEffects {
            for source in initial.plan.document.sources where source.role == .instrument {
                let mapped = (source.components ?? []).filter { $0.kind == .processor && $0.effect?.enabled == true }
                let slots = mapped.filter { $0.effect?.kind != 7 }
                let eq = mapped.filter { $0.effect?.kind == 7 }.prefix(1)
                effects[source.id] = Set(slots.map(\.id) + eq.map(\.id))
            }
        }
        var replacements: [String: String] = [:]
        if automaticEffects {
            for source in initial.plan.document.sources where source.role == .instrument {
                guard let reference = source.sampleReferences.first, source.sampleReferences.count == 1,
                      let separator = reference.range(of: " · ") else { continue }
                let modelName = String(reference[separator.upperBound...])
                guard !modelName.isEmpty, modelName.lowercased() != "unknown" else { continue }
                let sample = reference.hasPrefix("Nord sample ")
                let candidates = librarySounds.filter { entry in
                    (entry.id == factoryMatches[reference] ||
                        (factoryMatches[reference] == nil && entry.id.hasPrefix("nord-") &&
                         entry.id.hasPrefix("nord-sample-") == sample && entry.sound?.name == modelName)) &&
                        libraryContentIssues[entry.id] == nil
                }
                guard candidates.count == 1, let candidate = candidates.first else { continue }
                if (try? NordProgram.preview(bytes, archiveID: archiveID,
                    replacements: [source.id: candidate.id], entries: [candidate])) != nil {
                    replacements[source.id] = candidate.id
                }
            }
        }
        nordProgramPreview = effects.isEmpty && replacements.isEmpty ? initial : try NordProgram.preview(bytes, archiveID: archiveID,
            replacements: replacements, entries: librarySounds, effects: effects)
        nordProgramReplacements = replacements
        nordProgramEffects = effects
        libraryImportProgress = "Nord sections decoded. Missing source instruments and unsupported processing are listed in the report."
        if createPatch { assembleNordProgram(showConfirmation: false) }
    }

    func setNordProgramReplacement(_ sourceID:String,_ entryID:String?) {
        guard !libraryImportBusy,let reviewed=nordProgramPreview else{return}
        guard reviewed.plan.document.reviewedSharedHall==nil && reviewed.plan.document.reviewedSharedGraph==nil else{message="Remove the reviewed shared-processing replacement before changing Nord instruments or effects.";return}
        var replacements=nordProgramReplacements;replacements[sourceID]=entryID
        do {
            let updated=try NordProgram.preview(reviewed.bytes,archiveID:reviewed.plan.document.sourceArchiveID,replacements:replacements,entries:librarySounds,effects:nordProgramEffects)
            nordProgramReplacements=replacements;nordProgramPreview=updated
        } catch {message=error.localizedDescription}
    }
    func selectNordProgramEffect(_ sourceID:String,_ componentID:String,_ enabled:Bool) {
        guard !libraryImportBusy,let reviewed=nordProgramPreview else{return}
        guard reviewed.plan.document.reviewedSharedHall==nil && reviewed.plan.document.reviewedSharedGraph==nil else{message="Remove the reviewed shared-processing replacement before changing Nord instruments or effects.";return}
        var selections=nordProgramEffects,selected=selections[sourceID] ?? []
        if enabled {selected.insert(componentID)} else {selected.remove(componentID)}
        selections[sourceID]=selected
        do {
            let updated=try NordProgram.preview(reviewed.bytes,archiveID:reviewed.plan.document.sourceArchiveID,replacements:nordProgramReplacements,entries:librarySounds,effects:selections)
            nordProgramPreview=updated;nordProgramEffects=selections
        } catch {message=error.localizedDescription}
    }
    func assembleNordProgram(including selection:Set<String>?=nil,showConfirmation:Bool=true) {
        guard !patchLock,!libraryImportBusy,setlist.patches.count<128,let reviewed=nordProgramPreview else{return}
        do {
            let current=try NordProgram.preview(reviewed.bytes,archiveID:reviewed.plan.document.sourceArchiveID,replacements:nordProgramReplacements,entries:librarySounds,effects:nordProgramEffects)
            let baseline=try reviewed.plan.removingSharedHallReview().removingSharedGraphReview()
            guard current.plan.document==baseline.document,current.plan.preparedLayers==baseline.preparedLayers else {
                nordProgramPreview=current
                throw NordBundle.Failure(reason:"The sound library changed. Review the updated Nord sections before importing.")
            }
            var candidates = [try reviewed.plan.assemble(including: selection)]
            if !showConfirmation, let alternate = try NordProgram.alternateScene(in: reviewed.bytes) {
                let alternatePreview = try NordProgram.preview(reviewed.bytes, archiveID: current.plan.document.sourceArchiveID,
                    replacements: nordProgramReplacements, entries: librarySounds, effects: nordProgramEffects, sceneOverride: alternate)
                var alternatePatch = try alternatePreview.plan.assemble(including: selection)
                let baseName = reviewed.plan.document.name
                candidates[0].name = String(baseName.prefix(185)) + " · Scene " + (alternate == "I" ? "II" : "I")
                alternatePatch.name = String(baseName.prefix(185)) + " · Scene " + alternate
                candidates.append(alternatePatch)
            }
            guard !sessionRecoveryRequired, !settingsRecoveryRequired else {
                throw NordBundle.Failure(reason: "Recover the saved session before adding Nord patches.")
            }
            if let id = currentSetlistID { _ = try localSetlistLibrary().load(id: id) }
            var proposed = setlist
            proposed.patches.append(contentsOf: candidates)
            try proposed.validate()
            let archive=saveURL.deletingLastPathComponent().appendingPathComponent("Nord Program Sources",isDirectory:true).appendingPathComponent(current.plan.document.sourceArchiveID,isDirectory:true)
            try NordProgram.retain(current,to:archive)
            setlist = proposed
            if showConfirmation || (!automaticImportInProgress && candidates[0].layers.contains(where: \.loaded)) {
                choose(setlist.patches.count - candidates.count)
            }
            save()
            nordProgramPreview=nil;nordProgramReplacements=[:];nordProgramEffects=[:]
            libraryImportProgress = "Added \(candidates.count) Nord patch(es). Missing source instruments are listed in Patch Settings."
            if showConfirmation && message == nil { message = libraryImportProgress }
        } catch {message=error.localizedDescription}
    }
    func inspectNordBundle(_ url:URL, convert: Bool = false) {
        guard !libraryImportBusy else{return}
        discardNordImport()
        libraryImportBusy=true;libraryImportCancelRequested=false;nordInspecting=true
        let cancellation=NordNative.Cancellation();nordImportCancellation=cancellation
        libraryImportProgress="Inspecting Nord artist bundle…"
        Task { @MainActor in
            let access=url.startAccessingSecurityScopedResource()
            defer {if access{url.stopAccessingSecurityScopedResource()};libraryImportBusy=false;nordImportCancellation=nil;nordInspecting=false}
            do {
                if convert {
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("uwk-nord-bundle-" + UUID().uuidString)
                    importTaskGroups += 1
                    defer {
                        importTaskGroups -= 1
                        try? FileManager.default.removeItem(at: folder)
                    }
                    let staged = try await Task.detached {
                        try NordBundle.stageImport(url, to: folder, cancelled: { cancellation.requested })
                    }.value
                    let count = setlist.patches.count
                    var details: [String] = []
                    var installed: [URL: String] = [:]
                    nordInspecting = false
                    for file in staged.files {
                        guard !libraryImportCancelRequested else { break }
                        let dependencies = staged.dependenciesByProgram[file]
                        var bundleAssets: [String: String] = [:]
                        var ambiguous = Set<String>()
                        for dependency in dependencies ?? [] {
                            guard let id = installed[dependency] else { continue }
                            let name = dependency.lastPathComponent
                            if let other = bundleAssets[name], other != id { ambiguous.insert(name) }
                            bundleAssets[name] = id
                        }
                        for name in ambiguous { bundleAssets[name] = nil }
                        libraryImportBusy = false
                        let groups = importTaskGroups
                        libraryImportProgress = nil
                        _ = importNordFile(file, bundleAssets: bundleAssets)
                        await waitForImportStep(allowingGroups: groups)
                        libraryImportBusy = true
                        if let outcome = message ?? libraryImportProgress { details.append(file.lastPathComponent + " · " + outcome) }
                        message = nil
                        if dependencies == nil, !libraryImportCancelRequested {
                            let hash = try await Task.detached { try AssetDigest.sha256(file) }.value
                            let prefix = file.pathExtension.lowercased() == "npno" ? "nord-" : "nord-sample-"
                            let id = prefix + hash
                            if librarySounds.contains(where: { $0.id == id }), libraryContentIssues[id] == nil {
                                installed[file] = id
                            }
                        }
                    }
                    libraryImportProgress = (["Added \(setlist.patches.count - count) Nord patches from this bundle."] + details).joined(separator: "\n")
                    return
                }
                let candidate=try await Task.detached {try NordBundle.inspect(url,cancelled:{cancellation.requested})}.value
                try checkLibraryImportCancellation()
                nordBundleURL=url;nordBundlePreview=candidate
                libraryImportProgress="Bundle inspected. Programs remain untranslated; embedded pianos can be inspected individually."
            } catch {libraryImportProgress="Nord bundle inspection failed: "+error.localizedDescription}
        }
    }
    func inspectNordBundlePiano(_ name:String) {
        guard !libraryImportBusy,let url=nordBundleURL,let bundle=nordBundlePreview else{return}
        nordImportPreview=nil;nordImportBytes=nil
        inspectNordCandidate(url) { cancellation in
            let bytes=try NordBundle.piano(name,from:url,preview:bundle,cancelled:{cancellation.requested})
            let piano=try NordNative.preview(bytes)
            let notes=piano.notes+["Selected piano from "+bundle.sourceName+". Bundle directory fingerprint: "+bundle.identity+". This standalone piano does not recreate an artist program."]
            return (bytes,NordNative.Preview(name:piano.name,identity:piano.identity,index:piano.index,zones:piano.zones,notes:notes))
        }
    }
    private func inspectNordCandidate(_ url:URL,convert:Bool=false,prepare:@escaping (NordNative.Cancellation)throws->(Data,NordNative.Preview)) {
        libraryImportBusy=true;libraryImportCancelRequested=false
        let cancellation=NordNative.Cancellation();nordImportCancellation=cancellation
        nordInspecting=true
        libraryImportProgress="Inspecting Nord piano…"
        if convert { importTaskGroups += 1 }
        Task { @MainActor in
            let access=url.startAccessingSecurityScopedResource()
            defer {if access{url.stopAccessingSecurityScopedResource()};libraryImportBusy=false;nordImportCancellation=nil;nordInspecting=false;if convert { importTaskGroups -= 1 }}
            do {
                let candidate=try await Task.detached {try prepare(cancellation)}.value
                try checkLibraryImportCancellation()
                nordImportBytes=candidate.0;nordImportPreview=candidate.1
                libraryImportProgress="Nord piano prepared for attack-sample conversion."
                if convert {
                    libraryImportBusy = false
                    nordInspecting = false
                    importNordSound()
                    await waitForImportStep()
                }
            }catch{libraryImportProgress="Nord inspection failed: "+error.localizedDescription}
        }
    }
    func importNordSound() {
        guard !libraryImportBusy,let bytes=nordImportBytes,let preview=nordImportPreview,let rack=audio.externalRack else{return}
        libraryImportBusy=true;libraryImportCancelRequested=false
        let cancellation=NordNative.Cancellation();nordImportCancellation=cancellation
        nordImportBytes=nil;nordImportPreview=nil
        libraryImportProgress="Decoding Nord attack recordings…"
        Task { @MainActor in
            var prepared:NordNative.Prepared?,committed=false
            defer {
                if !committed,let prepared {for asset in prepared.assets {try? FileManager.default.removeItem(at:asset)}}
                libraryImportBusy=false;nordImportCancellation=nil
            }
            do {
                let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
                let original=try library.read()
                guard !original.contains(where:{$0.id==preview.identity}) else {
                    libraryImportProgress="This source is already in My Sounds. Existing edits were kept.";return
                }
                let template=try NordNative.template(),destination=rack.libraryURL
                let candidate=try await Task.detached {
                    try NordNative.prepare(bytes,preview:preview,library:destination,template:template,cancelled:{cancellation.requested})
                }.value
                prepared=candidate
                #if DEBUG
                try debugNordImportBeforeCommit?()
                #endif
                try checkLibraryImportCancellation()
                try commitNordSound(candidate, notes: preview.notes, library: library, original: original, destination: destination)
                committed = true
                libraryImportProgress="Added "+preview.name+" to My Sounds as an experimental attack-only instrument. Review Conversion Notes before performing."
            }catch{libraryImportProgress="Nord import not committed: "+error.localizedDescription}
        }
    }
    private func commitNordSound(_ candidate: NordNative.Prepared, notes: [String], library: SoundLibrary,
                                 original: [LibrarySound], destination: URL) throws {
        var layer = Layer(name: candidate.sound.name, instrument: -1, gain: 0.65)
        layer.external = candidate.sound
        layer.importedRack = candidate.sound.nativeSampler?.rack
        var entry = LibrarySound(id: candidate.identity, name: candidate.sound.name, collection: "My Sounds",
            sound: candidate.sound, layer: layer, conversionNotes: notes)
        if let file = candidate.sound.fileName {
            entry.managedFileSHA256 = try AssetDigest.sha256(destination.appendingPathComponent(file))
        }
        let entries = original + [entry]
        try library.commitImport(entries, replacing: original)
        librarySounds = entries
        refreshLibraryContent()
    }

    private func prepareLibrarySound(_ url:URL,sampleRoot:URL?)throws->(ExternalSound,[String]?,Layer?) {
        guard let rack=audio.externalRack else{throw ExternalInstrumentError.missingFile}
        guard !["adg","adv","alp"].contains(url.pathExtension.lowercased()) else{throw MainStagePatch.Failure.invalid("Import the original MainStage patch or EXS instrument instead.")}
        if let root=sampleRoot {
            let sound=try url.pathExtension.lowercased()=="exs" ? rack.importEXS(url,sampleRoot:root) : rack.importPreset(url,sampleRoot:root)
            if let program=sound.nativeSampler {var layer=Layer(name:sound.name,instrument:-1,gain:1);layer.external=sound;layer.importedRack=program.rack;return (sound,program.notes,layer)}
            return (sound,nil,nil)
        }
        return (try rack.importSound(url),nil,nil)
    }
    private func installLibrarySound(_ url:URL,sampleRoot:URL?,id:String?=nil)throws->ExternalSound {
        let (sound,notes,layer)=try prepareLibrarySound(url,sampleRoot:sampleRoot)
        let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
        var entry=LibrarySound(id:id ?? UUID().uuidString,name:sound.name,collection:"My Sounds",sound:sound,layer:layer,conversionNotes:notes)
        if ["exs","aupreset"].contains(url.pathExtension.lowercased()) {
            let access=url.startAccessingSecurityScopedResource();defer{if access{url.stopAccessingSecurityScopedResource()}}
            entry.originalInstrument=try StageKeysSampler.retainOriginal(url,library:saveURL.deletingLastPathComponent())
        }
        if let name=sound.fileName,let rack=audio.externalRack {
            entry.managedFileSHA256=try AssetDigest.sha256(rack.libraryURL.appendingPathComponent(name))
        }
        try library.append(entry);librarySounds=try library.read();refreshLibraryContent()
        return librarySounds.last(where:{$0.sound?.fileName==sound.fileName})?.sound ?? sound
    }
    /// One directory-backed check per saved sound, not per keystroke.
    func refreshLibraryContent() {
        guard let rack=audio.externalRack else{libraryContentIssues=[:];return}
        var issues:[String:LibraryContentIssue]=[:]
        for entry in librarySounds {
            guard let sound=entry.sound ?? entry.layer?.external else{continue}
            if let issue=rack.contentIssue(for:sound) {issues[entry.id]=issue}
        }
        libraryContentIssues=issues
    }
    /// Restore one sound whose managed file moved or was lost. The chosen file must
    /// carry the entry's exact identity, and the managed copy is verified inside
    /// the library before it is left in place, so no external path is ever trusted.
    func relinkLibrarySound(_ id:String,from url:URL) {
        guard let rack=audio.externalRack,let entry=librarySounds.first(where:{$0.id==id}),
              let sound=entry.sound ?? entry.layer?.external,let name=sound.fileName else {
            message="Choose a library sound with a saved file to restore.";return
        }
        let access=url.startAccessingSecurityScopedResource()
        defer {if access{url.stopAccessingSecurityScopedResource()}}
        do {
            guard let expected=entry.managedFileSHA256 else {
                message="This sound has no retained managed-file digest. Import it as a new sound; its filename alone cannot verify a repair.";return
            }
            guard LibraryRepair.accepts(candidateName:url.lastPathComponent,digest:try? AssetDigest.sha256(url),
                                        originalDigest:expected,storedName:name) else {
                message="That file is not \(name). Choose the matching sound file, or import it as a new sound.";return
            }
            try LibraryAssetRepair.restore(named:name,from:url,to:rack.libraryURL) { temporary in
                guard try AssetDigest.sha256(temporary)==expected,
                      ExternalInstrumentRack.contentIssue(in:temporary,kind:sound.kind)==nil else {throw LibraryAssetRepair.Failure.verificationFailed}
            }
            refreshLibraryContent()
            message=libraryContentIssues[id]==nil ? "Restored \(name). The sound is ready to add again.":"Copied \(name), but this sound still reports missing content."
        } catch { message="Could not restore \(name): \(error.localizedDescription)" }
    }
    /// Repair a sampler preset whose samples were moved: re-resolve the retained
    /// original (or the managed preset when no original was kept) against the
    /// folder the user points at, copy the samples back into managed storage and
    /// publish the rewritten preset. Nothing changes unless the repaired preset
    /// reports no content issue, and the previous managed files are kept because
    /// saved patches may still reference them.
    func relinkLibrarySamples(_ id:String,from folder:URL) {
        guard let rack=audio.externalRack,let entry=librarySounds.first(where:{$0.id==id}),
              let sound=entry.sound ?? entry.layer?.external,sound.kind == .samplerPreset,
              let name=sound.fileName else {
            message="Choose a sampler sound that reports missing samples to repair.";return
        }
        let access=folder.startAccessingSecurityScopedResource()
        defer {if access{folder.stopAccessingSecurityScopedResource()}}
        let libraryDirectory=saveURL.deletingLastPathComponent()
        let source=entry.originalInstrument.map{libraryDirectory.appendingPathComponent($0.file)}
            ?? rack.libraryURL.appendingPathComponent(name)
        func discardManaged(_ preset:URL) {
            try? FileManager.default.removeItem(at:preset)
            try? FileManager.default.removeItem(at:URL(fileURLWithPath:preset.deletingPathExtension().path+"-samples"))
        }
        do {
            let repaired:ExternalSound
            if source.pathExtension.lowercased() == "exs" {repaired=try rack.importEXS(source,sampleRoot:folder)}
            else {repaired=try rack.importPreset(source,sampleRoot:folder)}
            guard let repairedName=repaired.fileName else {throw ExternalInstrumentError.unsupportedFormat}
            let repairedPreset=rack.libraryURL.appendingPathComponent(repairedName)
            guard ExternalInstrumentRack.contentIssue(in:repairedPreset,kind:.samplerPreset)==nil else {
                discardManaged(repairedPreset)
                message="Those samples do not complete \(name). Choose the folder that holds all of its samples; nothing was changed."
                return
            }
            do {try ExternalInstrumentRack.validateRepairedPreset(repairedPreset,library:rack.libraryURL)}
            catch {discardManaged(repairedPreset);message=error.localizedDescription;return}
            var updated=librarySounds
            guard let index=updated.firstIndex(where:{$0.id==id}) else{discardManaged(repairedPreset);return}
            // The repaired preset has new bytes, so the stored managed-file digest
            // must describe the published file. A preset rebuilt from a retained
            // original is named after its content, so the entry keeps the name the
            // user already sees instead of exposing that digest.
            guard let repairedDigest=try? AssetDigest.sha256(repairedPreset) else {
                discardManaged(repairedPreset)
                message="Could not repair \(name): the repaired preset could not be read."
                return
            }
            var restored=repaired
            restored.name=sound.name
            updated[index].sound=restored
            updated[index].managedFileSHA256=repairedDigest
            if updated[index].layer?.external != nil {updated[index].layer?.external=restored}
            do {try SoundLibrary(url:libraryDirectory.appendingPathComponent("sound-library.json")).commitImport(updated,replacing:librarySounds)}
            catch {
                discardManaged(repairedPreset)
                // Another process changed the catalog since this repair read it. Publish
                // nothing rather than replacing that edit with a stale snapshot, and let
                // the caller retry against the refreshed catalog.
                if let current=try? SoundLibrary(url:libraryDirectory.appendingPathComponent("sound-library.json")).read() {librarySounds=current}
                refreshLibraryContent()
                message="Could not save the repaired sound because the library changed while it was being repaired: \(error.localizedDescription)";return
            }
            librarySounds=updated;refreshLibraryContent()
            message=libraryContentIssues[id]==nil ? "Reconnected \(restored.name). The sound is ready to add again.":"Copied \(restored.name), but this sound still reports missing content."
        } catch {message="Could not repair \(name): \(error.localizedDescription)"}
    }
    /// Remove one user-imported sound from My Sounds. The managed preset/sample bytes
    /// are left in place because saved patches, setlists and snapshots reference them
    /// by file name; removing the catalog entry must never make saved work unplayable.
    /// Bundled and optional-library entries are not user imports and stay listed.
    @discardableResult
    func removeLibrarySound(_ id:String) -> LibrarySound? {
        guard !libraryImportBusy else{message="Wait for the running library import to finish before removing a sound.";return nil}
        guard let entry=librarySounds.first(where:{$0.id==id}) else{message="That sound is no longer in the library. Refresh and try again.";return nil}
        guard entry.collection=="My Sounds" else{message="Only sounds you imported into My Sounds can be removed here. \(entry.name) belongs to \(entry.collection).";return nil}
        let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
        let removed:LibrarySound
        do { removed=try library.delete(id:id) }
        catch {message="Could not remove \(entry.name): \(error.localizedDescription)";return nil}
        // The removal is committed, so the row leaves the published catalog even
        // when the follow-up read fails; that is a refresh problem, not a failed
        // removal. The managed file stays so saved patches keep playing.
        librarySounds.removeAll{$0.id==id};refreshLibraryContent()
        do { librarySounds=try library.read();refreshLibraryContent() }
        catch {message="Removed \(removed.name) from My Sounds, but the catalog could not be re-read: \(error.localizedDescription). Its file stays in the library folder so saved patches keep playing.";return removed}
        message="Removed \(removed.name) from My Sounds. Its file stays in the library folder so saved patches keep playing. Use Undo to restore the entry with its tags and settings."
        return removed
    }
    /// Undo one removal by appending the exact entry that removal reported. The
    /// managed file was never deleted, so this restores the entry's tags, saved
    /// settings and identity instead of re-importing a file and losing them.
    @discardableResult
    func restoreLibrarySound(_ entry: LibrarySound) -> Bool {
        guard !libraryImportBusy else{message="Wait for the running library import to finish before restoring a sound.";return false}
        guard !librarySounds.contains(where:{$0.id==entry.id}) else{message="\(entry.name) is already in My Sounds.";return false}
        let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
        do { try library.append(entry) }
        catch {message="Could not restore \(entry.name): \(error.localizedDescription)";return false}
        librarySounds.append(entry);refreshLibraryContent()
        // A read after the committed append only replaces the local copy; the
        // restored entry is already published and is not rolled back on failure.
        if let refreshed=try? library.read() {librarySounds=refreshed;refreshLibraryContent()}
        message="Restored \(entry.name) to My Sounds."
        return true
    }
    @discardableResult
    func importLibrarySound(_ url:URL,sampleRoot:URL?=nil)->ExternalSound? {
        guard !libraryImportBusy else{message="A sound library import is already running.";return nil}
        do {
            return try installLibrarySound(url,sampleRoot:sampleRoot)
        }catch{message=error.localizedDescription;return nil}
    }
    /// Add several user-selected files as one catalog transaction (#8). Every
    /// accepted file is prepared first; nothing is committed until the batch is
    /// complete, a repeated or already-installed source is skipped by content
    /// identity, and a rejected batch leaves the catalog bytes unchanged.
    func importLibrarySounds(_ urls:[URL],sampleRoot:URL?=nil) {
        guard !libraryImportBusy else{message="A sound library import is already running.";return}
        let sources=LibraryBulkImport.uniqueSources(urls)
        guard !sources.isEmpty else{message="Choose at least one sound file.";return}
        guard sampleRoot==nil,sources.count<=512,sources.allSatisfy({!LibraryBulkImport.needsSampleFolder($0)}) else{message="Choose up to 512 self-contained audio or sound-bank files. Sampler instruments require their separate sample-folder flow.";return}
        libraryImportCancelRequested=false;libraryImportBusy=true
        Task { @MainActor in
            var owned=Set<URL>(),committed=false
            defer{if !committed {for file in owned {try? FileManager.default.removeItem(at:file)}};libraryImportBusy=false}
            do {
                let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
                let original=try library.read()
                var entries=original
                var outcomes:[LibraryBulkImport.Outcome]=[]
                for url in sources {
                    if libraryImportCancelRequested {break}
                    libraryImportProgress="Preparing "+LibraryBulkImport.displayName(url)
                    await Task.yield()
                    if libraryImportCancelRequested {break}
                    let access=url.startAccessingSecurityScopedResource()
                    var preparedFile:URL?
                    do {
                        let digest=try AssetDigest.sha256(url)
                        // Check what was actually prepared, not what was attempted:
                        // a failed file must not reserve its content for a later one.
                        if let name=LibraryBulkImport.duplicateName(digest:digest,in:original) {
                            outcomes.append(.skipped(name:LibraryBulkImport.displayName(url),reason:"Already in My Sounds as "+name))
                        } else if LibraryBulkImport.duplicateName(digest:digest,in:entries) != nil {
                            outcomes.append(.skipped(name:LibraryBulkImport.displayName(url),reason:"Same content as another selected file"))
                        } else {
                            let (sound,notes,layer)=try prepareLibrarySound(url,sampleRoot:nil)
                            var entry=LibrarySound(id:UUID().uuidString,name:sound.name,collection:"My Sounds",sound:sound,layer:layer,conversionNotes:notes)
                            guard let name=sound.fileName,let rack=audio.externalRack,LibraryRepair.safeName(name) else{throw ExternalInstrumentError.unsupportedFormat}
                            let managed=rack.libraryURL.appendingPathComponent(name);preparedFile=managed
                            let actual=try AssetDigest.sha256(managed)
                            guard actual==digest else{throw MainStagePatch.Failure.invalid("The source changed during import. Select the original file and retry.")}
                            entry.managedFileSHA256=actual
                            try SoundLibrary.validate([entry])
                            owned.insert(managed);preparedFile=nil
                            entries.append(entry)
                            outcomes.append(.added(name:sound.name))
                        }
                    } catch {if let preparedFile {try? FileManager.default.removeItem(at:preparedFile)};outcomes.append(.failed(name:LibraryBulkImport.displayName(url),reason:LibraryBulkImport.failureReason(error)))}
                    if access {url.stopAccessingSecurityScopedResource()}
                }
                libraryImportProgress="Prepared \(LibraryBulkImport.addedNames(outcomes).count) sounds. Checking library before commit…"
                await Task.yield()
                guard !libraryImportCancelRequested else {
                    libraryImportProgress="Import cancelled. No prepared catalog entries were committed.";return
                }
                guard !LibraryBulkImport.addedNames(outcomes).isEmpty else {
                    libraryImportProgress=LibraryBulkImport.summary(outcomes);return
                }
                try library.commitImport(entries,replacing:original)
                committed=true;librarySounds=entries;refreshLibraryContent()
                libraryImportProgress=LibraryBulkImport.summary(outcomes)
            }catch{libraryImportProgress="Import not committed: "+error.localizedDescription}
        }
    }
    @Published var portableImportIssues:[String]=[]
    #if os(macOS)
    func exportPersonalSoundLibrary(ids:Set<String>?=nil) {
        guard !libraryImportBusy else{return}
        let entries=librarySounds.filter{ids?.contains($0.id) ?? (LibraryBackup.portabilityIssue($0)==nil)}
        guard !entries.isEmpty,entries.allSatisfy({LibraryBackup.portabilityIssue($0)==nil}) else{message="Select native sampler sounds for personal device transfer.";return}
        let panel=NSSavePanel();panel.nameFieldStringValue="Personal Sounds.stagekeyspack";panel.canCreateDirectories=true
        panel.allowedContentTypes=[UTType(exportedAs:"studio.stagekeys.personal-pack")]
        guard panel.runModal() == .OK,let destination=panel.url else{return}
        libraryImportBusy=true
        let root=saveURL.deletingLastPathComponent()
        Task { @MainActor in
            defer{libraryImportBusy=false}
            do {try await Task.detached {try LibraryBackup.exportArchive(entries,library:root,to:destination)}.value;message="Created a personal pack with \(entries.count) native sounds. Session files and plug-in snapshots are excluded."}
            catch{message="Could not create personal pack: \(error.localizedDescription)"}
        }
    }
    #endif
    func importLibraryBackup(_ folder:URL) {
        guard !libraryImportBusy else{return}
        libraryImportCancelRequested=false;libraryImportBusy=true
        Task { @MainActor in
            let access=folder.startAccessingSecurityScopedResource()
            defer{libraryImportBusy=false;if access{folder.stopAccessingSecurityScopedResource()}}
            let extracted=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer{try? FileManager.default.removeItem(at:extracted)}
            var preparedAssets=Set<URL>(),committed=false
            defer{if !committed{for asset in preparedAssets{try? FileManager.default.removeItem(at:asset)}}}
            do {
                portableImportIssues=[]
                let root:URL
                if folder.pathExtension.lowercased()=="stagekeyspack" {
                    libraryImportProgress="Verifying personal sound pack…"
                    root=try await Task.detached {try PersonalSoundArchive.unpack(folder,to:extracted)}.value
                } else{root=folder}
                try checkLibraryImportCancellation()
                let pack=try LibraryBackup.read(root)
                portableImportIssues=pack.sounds.compactMap{entry in
                    guard let sound=entry.sound ?? entry.layer?.external else{return entry.name+": unconverted host preset"}
                    return sound.kind == .samplerPreset ? nil:entry.name+": "+(LibraryBackup.portabilityIssue(entry) ?? "This device cannot install this entry.")
                }
                guard portableImportIssues.isEmpty else{throw MainStagePatch.Failure.invalid("Pack not installed: "+portableImportIssues.prefix(12).joined(separator:"; "))}
                let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
                let original=try library.read()
                var entries=original,imported=0,skipped=0,failures:[String]=[]
                var installedPresets:[String:ExternalSound]=[:]
                guard let rack=audio.externalRack else{throw ExternalInstrumentError.unsupportedFormat}
                for var entry in pack.sounds {
                    guard !entries.contains(where:{$0.id==entry.id}) else{skipped+=1;continue}
                    guard let sound=entry.sound ?? entry.layer?.external,sound.kind == .samplerPreset else{skipped+=1;continue}
                    libraryImportProgress="Preparing library sound: "+entry.name;await Task.yield();try checkLibraryImportCancellation()
                    let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".aupreset")
                    defer{try? FileManager.default.removeItem(at:temp)}
                    let assetsBefore=managedImportAssets()
                    var createdSound:ExternalSound?,createdOriginal:StageKeysSampler.Original?
                    do {
                        var installed:ExternalSound
                        if let file=sound.fileName,let cached=installedPresets[file] {installed=cached}
                        else {
                            try LibraryBackup.preset(sound,pack:pack,to:temp)
                            installed=try rack.importPreset(temp,sampleRoot:pack.root)
                            createdSound=installed
                            if let file=sound.fileName {installedPresets[file]=installed}
                        }
                        installed.name=sound.name
                        if let originalName = sound.fileName, LibrarySound.validPortablePresetAlias(originalName) {
                            let inherited = (entry.portablePresetAliases ?? []).filter { $0 != originalName }
                            entry.portablePresetAliases = Array(inherited.suffix(31)) + [originalName]
                        }
                        entry.sound=installed;entry.hostPath=nil
                        entry.managedFileSHA256 = try installed.fileName.map { try AssetDigest.sha256(rack.libraryURL.appendingPathComponent($0)) }
                        if entry.layer != nil {entry.layer?.external=installed;entry.layer?.pluginState=nil}
                        if let original=entry.originalInstrument {
                            let source=try LibraryBackup.asset(original.file,in:pack.root,manifest:pack.manifest)
                            entry.originalInstrument=try StageKeysSampler.retainOriginal(source,library:saveURL.deletingLastPathComponent())
                            createdOriginal=entry.originalInstrument
                        }
                        entries.append(entry);imported+=1
                        preparedAssets.formUnion(assetsForImportedSound(createdSound,original:createdOriginal).subtracting(assetsBefore))
                    }catch{for asset in assetsForImportedSound(createdSound,original:createdOriginal).subtracting(assetsBefore){try? FileManager.default.removeItem(at:asset)};failures.append(entry.name+": "+error.localizedDescription)}
                }
                try checkLibraryImportCancellation()
                guard failures.isEmpty else {throw MainStagePatch.Failure.invalid("Import not committed: "+failures.prefix(6).joined(separator:"; "))}
                try library.commitImport(entries,replacing:original);librarySounds=entries
                committed=true
                libraryImportProgress="Imported \(imported) library sounds with their rack processing; \(skipped) existing/archive entries skipped. "+failures.prefix(6).joined(separator:"; ")
            }catch{libraryImportProgress=error.localizedDescription}
        }
    }
    func updateSamplerEnvelopes() {
        guard !libraryImportBusy else{return}
        let root=saveURL.deletingLastPathComponent()
        do {
            // Keep both library metadata and user patches recoverable.
            let backup=root.appendingPathComponent("Sampler Backups/"+UUID().uuidString,isDirectory:true)
            try FileManager.default.createDirectory(at:backup,withIntermediateDirectories:true)
            for file in ["sound-library.json","setlist.json"] {
                let source=root.appendingPathComponent(file)
                if FileManager.default.fileExists(atPath:source.path){try FileManager.default.copyItem(at:source,to:backup.appendingPathComponent(file))}
            }
            var entries=librarySounds,updates:[String:ExternalSound]=[:],failures:[String]=[]
            for entry in entries {
                guard let sound=entry.sound,let program=sound.nativeSampler,((program.conversionVersion ?? 1)<6 || program.voiceControls?.amplitudeVelocity==nil),let original=entry.originalInstrument,let file=sound.fileName,updates[file]==nil else{continue}
                do {updates[file]=try StageKeysSampler.updatePlayback(sound,original:original,library:root)}
                catch{failures.append(entry.name+": "+error.localizedDescription)}
            }
            guard !updates.isEmpty else{libraryImportProgress="No sampler playback settings were changed. "+failures.joined(separator:"; ");return}
            for i in entries.indices {
                if let file=entries[i].sound?.fileName,let updated=updates[file]{entries[i].managedFileSHA256=nil;entries[i].sound?.nativeSampler=updated.nativeSampler;entries[i].conversionNotes=Array(Set((entries[i].conversionNotes ?? [])+(updated.nativeSampler?.notes ?? []))).sorted()}
                if let file=entries[i].layer?.external?.fileName,let updated=updates[file]{entries[i].managedFileSHA256=nil;entries[i].layer?.external?.nativeSampler=updated.nativeSampler}
            }
            try SoundLibrary(url:root.appendingPathComponent("sound-library.json")).write(entries);librarySounds=entries
            panic()
            for p in setlist.patches.indices {for l in setlist.patches[p].layers.indices {
                if let file=setlist.patches[p].layers[l].external?.fileName,let updated=updates[file]{setlist.patches[p].layers[l].external?.nativeSampler=updated.nativeSampler}
            }}
            applyPatch();save()
            libraryImportProgress="Updated \(updates.count) sampler instruments. Original samples, rack effects and patch settings are preserved. "+failures.joined(separator:"; ")
        }catch{libraryImportProgress=error.localizedDescription}
    }
    func mainStageProcessing(_ channel:Int)throws->MainStageProcessing.Draft {
        guard let report=mainStageImportReport,let id=report.sourceArchiveID,UUID(uuidString:id) != nil,report.channels.indices.contains(channel) else{throw MainStagePatch.Failure.invalid("Import the MainStage source patch again to preview its processing.")}
        let root=saveURL.deletingLastPathComponent().appendingPathComponent("MainStage Sources/"+id+"/Source.patch",isDirectory:true)
        let document=try PropertyListSerialization.propertyList(from:MainStagePatch.verifiedRead(root.appendingPathComponent("data.plist"),in:root,sha256:report.preservedFiles["data.plist"]),options:[],format:nil) as? [String:Any]
        let channels=document?["channels"] as? [[String:Any]]
        let source=channels?.first(where:{$0["Filename"] as? String==report.channels[channel].file})
        var draft=try MainStageProcessing.translate(MainStagePatch.verifiedRead(root.appendingPathComponent(report.channels[channel].file),in:root,sha256:report.channels[channel].sha256),channelID:source?["Channel_instID"] as? Int)
        if let source {MainStageProcessing.channelSettings(source,to:&draft)}
        draft.hasMIDITransform=source?["MIDITransform"] != nil
        return draft
    }
    private func managedImportAssets()->Set<URL> {
        let root=saveURL.deletingLastPathComponent()
        return Set(["Imported Sounds","Original Instruments"].flatMap{(try? FileManager.default.contentsOfDirectory(at:root.appendingPathComponent($0),includingPropertiesForKeys:nil)) ?? []})
    }
    private func assetsForImportedSound(_ sound:ExternalSound?,original:StageKeysSampler.Original?)->Set<URL> {
        let root=saveURL.deletingLastPathComponent(),sounds=root.appendingPathComponent("Imported Sounds")
        var result=Set<URL>()
        if let name=sound?.fileName,name==URL(fileURLWithPath:name).lastPathComponent {
            let preset=sounds.appendingPathComponent(name);result.insert(preset)
            if let data=try? RecoverableSessionFile.read(preset,limit:16_000_000),
               let state=try? PropertyListSerialization.propertyList(from:data,options:[],format:nil) as? [String:Any],
               let references=state["file-references"] as? [String:String] {
                for path in references.values where path.hasPrefix(sounds.path+"/") {
                    let relative=String(path.dropFirst(sounds.path.count+1))
                    if let first=relative.split(separator:"/").first,first != ".." {result.insert(sounds.appendingPathComponent(String(first)))}
                }
            }
        }
        if let original {result.insert(root.appendingPathComponent(original.file))}
        return result
    }
    /// Convert the selected channels: sampler channels from the chosen EXS folder, and
    /// channels whose saved third-party Audio Unit is installed here. `installedAudioUnits`
    /// exists so a conversion can be verified without third-party plug-ins present.
    func importMainStageSamplers(_ folder:URL,installedAudioUnits:[ExternalAUIdentity]?=nil,allowPartial:Bool=false,automaticEffects:Bool=false,createPatch:Bool=false) {
        guard !libraryImportBusy,let report=mainStageImportReport else{return}
        let selection=selectedMainStageChannels
        let names=Set(report.channels.enumerated().filter{selection.contains($0.offset)}.flatMap{$0.element.instruments})
        let audioUnitChannels=report.channels.enumerated().filter{selection.contains($0.offset) && $0.element.instruments.isEmpty && !$0.element.thirdPartyAudioUnits.isEmpty}
        guard names.count<=64 else{libraryImportProgress="This patch references too many sampler instruments; choose a narrower selection.";return}
        guard !names.isEmpty || !audioUnitChannels.isEmpty else {
            libraryImportProgress = "No supported EXS instruments or saved Audio Units were available."
            if createPatch { previewMainStageStrips(); assembleMainStageStrips(showConfirmation: false) }
            return
        }
        libraryImportCancelRequested=false;libraryImportBusy=true
        let discovered=mainStageDiscoveryCandidates;mainStageDiscoveryCandidates=nil
        mainStageOutcomes=report.channels.enumerated().map{MainStageChannelOutcome(id:$0.offset,name:$0.element.name,state:selection.contains($0.offset) ? .pending:.unsupported,detail:selection.contains($0.offset) ? "Waiting":$0.element.nativeInstrumentStatus)}
        func outcome(_ index:Int,_ state:MainStageChannelOutcome.State,_ detail:String,_ sound:String?=nil) {
            mainStageOutcomes[index].state=state;mainStageOutcomes[index].detail=detail
            if let sound {mainStageOutcomes[index].soundIDs=[sound]}
        }
        Task { @MainActor in
            let access=folder.startAccessingSecurityScopedResource()
            defer{libraryImportBusy=false;if access{folder.stopAccessingSecurityScopedResource()}}
            var preparedAssets=Set<URL>(),committed=false
            defer{if !committed {for asset in preparedAssets {try? FileManager.default.removeItem(at:asset)}}}
            do {
                if report.concertSelection != nil {
                    guard let archive=report.sourceArchiveID,UUID(uuidString:archive) != nil else{throw MainStagePatch.Failure.invalid("Invalid retained concert identity.")}
                    let source=saveURL.deletingLastPathComponent().appendingPathComponent("MainStage Sources/"+archive+"/Source.patch",isDirectory:true)
                    try await MainStageConcert.verifyRetained(report,in:source,cancelled:{self.libraryImportCancelRequested})
                }
                // A folder explicitly chosen after preflight must be searched even
                // when discovery already cached candidates. Merge both sources;
                // never let stale preflight results hide a newly authorized EXS.
                let files=names.isEmpty ? []:try MainStagePatch.findSamplerInstruments(names,in:folder)
                let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
                let original=try library.read()
                var entries=original,imported=0,skipped=0,failures:[String]=[]
                let committedIDs=Set(original.map(\.id))
                for (channelIndex,channel) in report.channels.enumerated() where selection.contains(channelIndex) && !channel.instruments.isEmpty {
                    guard channel.unsupportedInstrumentFamily == nil else {outcome(channelIndex,.unsupported,channel.nativeInstrumentStatus);failures.append(channel.name+": "+channel.nativeInstrumentStatus);continue}
                    guard channel.instruments.count==1,let name=channel.instruments.first else{outcome(channelIndex,.unsupported,"Multiple sampler instruments require channel topology translation; none were silently flattened.");failures.append(channel.name+": layered sampler selection requires translation");continue}
                    var candidates=discovered?[name] ?? []
                    let folderCandidates=files.filter{$0.lastPathComponent==name}.compactMap{try? MainStageDiscovery.candidate(file:$0,samples:folder)}
                    candidates += folderCandidates
                    var candidateKeys=Set<String>()
                    candidates=candidates.filter{candidateKeys.insert($0.file.standardizedFileURL.path+"\n"+$0.samples.standardizedFileURL.path).inserted}
                    let playable=candidates.filter{$0.sampleIssue==nil && $0.identity != nil}
                    // The folder the user just chose settles a conflict between cached
                    // candidates when it supplies exactly one playable identity; a folder
                    // that itself holds several identities is still ambiguous.
                    let folderPaths=Set(folderCandidates.map{$0.file.standardizedFileURL.path})
                    let chosen=playable.filter{folderPaths.contains($0.file.standardizedFileURL.path)}
                    let chosenIdentities=Set(chosen.compactMap(\.identity))
                    let selected:MainStageDiscovery.Candidate?
                    if chosenIdentities.count==1 {selected=chosen.first}
                    else if chosenIdentities.isEmpty && Set(playable.compactMap(\.identity)).count==1 {selected=playable[0]}
                    else {selected=nil}
                    guard let selected else{let reason=playable.isEmpty ? (candidates.compactMap(\.sampleIssue).first ?? "Instrument not found in searched locations; choose its sample folder."):chosenIdentities.count>1 ? "The chosen folder holds more than one playable version of this sampler instrument; choose the folder holding the intended one.":"Different EXS maps or sample contents share this filename; choose the intended source folder.";outcome(channelIndex,.needsSamples,reason);failures.append(name+": "+reason);continue}
                    libraryImportProgress="Importing MainStage channel: "+channel.name
                    await Task.yield();try checkLibraryImportCancellation()
                    let assetsBefore=managedImportAssets()
                    var createdSound:ExternalSound?,createdOriginal:StageKeysSampler.Original?
                    do {
                        let processing=try mainStageProcessing(channelIndex)
                        // The conversion ID and the retained original must describe the
                        // identity that was actually selected, not the first cached one.
                        let identity=selected.identity!
                        let id=try MainStagePatch.conversionID(report,channel:channel,variant:identity)
                        if let existing=entries.firstIndex(where:{$0.id==id}) {
                            entries[existing].sourceArchiveID=report.sourceArchiveID
                            if ImportedSoundNames.roleLabel(entries[existing].name) {
                                let old=entries[existing].name;entries[existing].name=ImportedSoundNames.authored([entries[existing].sound?.name]) ?? channel.soundName
                                if entries[existing].layer?.name==old {entries[existing].layer!.name=entries[existing].name}
                            }
                            outcome(channelIndex,committedIDs.contains(id) ? .duplicate:.prepared,committedIDs.contains(id) ? "Already installed; personal edits retained.":"Shares a conversion with an earlier channel in this import.",id)
                            skipped+=1;continue
                        }
                        var prepared:(ExternalSound,[String]?,Layer?)?
                        var preparationError:Error?
                        var importedCandidate=selected
                        // Only the selected identity may be imported; equivalent candidates
                        // (same EXS map and samples) stay available as fallbacks.
                        for candidate in playable where candidate.identity == identity {
                            let access=candidate.samples.startAccessingSecurityScopedResource();defer{if access{candidate.samples.stopAccessingSecurityScopedResource()}}
                            do {prepared=try prepareLibrarySound(candidate.file,sampleRoot:candidate.samples);importedCandidate=candidate;break}
                            catch{preparationError=error}
                        }
                        guard let (sound,notes,template)=prepared else {
                            let error=preparationError ?? ExternalInstrumentError.missingFile
                            let detail=error.localizedDescription
                            if detail.localizedCaseInsensitiveContains("sample") && (detail.localizedCaseInsensitiveContains("missing") || detail.localizedCaseInsensitiveContains("choose")) {
                                outcome(channelIndex,.needsSamples,detail)
                                failures.append(channel.name+": "+detail)
                                continue
                            }
                            throw error
                        }
                        createdSound=sound
                        var layer=template ?? Layer(name:channel.name,instrument:-1,gain:1)
                        layer.name=ImportedSoundNames.text(sound.name) ?? channel.soundName;layer.external=sound
                        let applied=try automaticEffects ? processing.applyingAutomatically(to: layer) : processing.applying(to: layer, selection: mainStageSelection(channelIndex))
                        layer=applied.layer
                        let original=try StageKeysSampler.retainOriginal(importedCandidate.file,library:saveURL.deletingLastPathComponent())
                        createdOriginal=original
                        // One layer hosts one instrument: a channel that also saved an Audio
                        // Unit keeps that state in the archive instead of losing it silently.
                        let audioUnitNotes=channel.thirdPartyAudioUnits.first.map{["the channel also saved \($0.name); this layer hosts the converted sampler only, so its plug-in state stays in the archive."]} ?? []
                        let entry=LibrarySound(id:id,name:layer.name,collection:"MainStage Patches",sound:sound,layer:layer,sourceArchiveID:report.sourceArchiveID,conversionNotes:MainStageProcessing.conversionNotes((notes ?? [])+processing.issues+applied.notes+applied.omitted+audioUnitNotes),originalInstrument:original)
                        entries.append(entry)
                        outcome(channelIndex,.prepared,"Converted with source settings; review compatibility notes.",id)
                        preparedAssets.formUnion(assetsForImportedSound(createdSound,original:createdOriginal).subtracting(assetsBefore))
                        imported+=1
                    }catch{for asset in assetsForImportedSound(createdSound,original:createdOriginal).subtracting(assetsBefore){try? FileManager.default.removeItem(at:asset)};outcome(channelIndex,.failed,error.localizedDescription);failures.append(channel.name+": "+error.localizedDescription)}
                }
                if !audioUnitChannels.isEmpty {
                    let installed=installedAudioUnits ?? ExternalInstrumentRack.instruments()
                    for (channelIndex,channel) in audioUnitChannels {
                        guard channel.thirdPartyAudioUnits.count==1,let unit=channel.thirdPartyAudioUnits.first else{outcome(channelIndex,.unsupported,"Multiple saved Audio Units require manual setup.");failures.append(channel.name+": multiple saved Audio Units in one channel require manual setup");continue}
                        libraryImportProgress="Hosting \(unit.name) for MainStage channel: "+channel.name
                        await Task.yield();try checkLibraryImportCancellation()
                        do {
                            guard let archiveID=report.sourceArchiveID else{throw MainStagePatch.Failure.invalid("Import the MainStage source patch again to host its Audio Units.")}
                            let root=saveURL.deletingLastPathComponent().appendingPathComponent("MainStage Sources/"+archiveID+"/Source.patch",isDirectory:true)
                            let data=try MainStagePatch.verifiedRead(root.appendingPathComponent(channel.file),in:root,sha256:channel.sha256)
                            guard let state=MainStageAudioUnit.state(for:unit,in:data) else{throw MainStagePatch.Failure.invalid("its saved Audio Unit state could not be read; retain the source or re-save the strip.")}
                            let hosted=try MainStageAudioUnit.hostedLayer(name:channel.soundName,device:unit,state:state,installed:installed)
                            let processing=try mainStageProcessing(channelIndex)
                            // Use original strip/metadata bytes, not reserialized plug-in
                            // state, while including separately saved channel settings.
                            let id=try MainStagePatch.conversionID(report,channel:channel,variant:"audio-unit")
                            if let existing=entries.firstIndex(where:{$0.id==id}) {
                                entries[existing].sourceArchiveID=archiveID
                                if ImportedSoundNames.roleLabel(entries[existing].name) {
                                    let old=entries[existing].name;entries[existing].name=channel.soundName
                                    if entries[existing].layer?.name==old {entries[existing].layer!.name=channel.soundName}
                                }
                                outcome(channelIndex,committedIDs.contains(id) ? .duplicate:.prepared,committedIDs.contains(id) ? "Already installed; personal edits retained.":"Shares a conversion with an earlier channel in this import.",id)
                                skipped+=1;continue
                            }
                            let applied=try automaticEffects ? processing.applyingAutomatically(to: hosted.layer) : processing.applying(to: hosted.layer, selection: mainStageSelection(channelIndex))
                            entries.append(LibrarySound(id:id,name:applied.layer.name,collection:"MainStage Patches",sound:applied.layer.external,layer:applied.layer,sourceArchiveID:archiveID,conversionNotes:MainStageProcessing.conversionNotes(hosted.notes+processing.issues+applied.notes+applied.omitted)))
                            outcome(channelIndex,.prepared,"Hosted instrument requires its installed Audio Unit.",id)
                            imported+=1
                        }catch{outcome(channelIndex,.failed,error.localizedDescription);failures.append(channel.name+": "+error.localizedDescription)}
                    }
                }
                try checkLibraryImportCancellation()
                guard failures.isEmpty || allowPartial && (createPatch || imported+skipped>0) else{throw MainStagePatch.Failure.invalid("Import not committed: "+failures.prefix(6).joined(separator:"; "))}
                try library.commitImport(entries,replacing:original);librarySounds=entries
                committed=true
                for index in mainStageOutcomes.indices where mainStageOutcomes[index].state == .prepared {mainStageOutcomes[index].state = .converted}
                libraryImportProgress="Added \(imported) sounds · \(skipped) already installed · \(failures.count) need attention. Review conversion notes for unsupported routing and processing. "+failures.joined(separator:"; ")
                if createPatch {
                    libraryImportBusy = false
                    previewMainStageStrips()
                    assembleMainStageStrips(showConfirmation: false)
                }
            }catch{
                for index in mainStageOutcomes.indices where mainStageOutcomes[index].state.awaitingCommit {mainStageOutcomes[index].state = libraryImportCancelRequested ? .cancelled:.failed;mainStageOutcomes[index].detail=error.localizedDescription}
                libraryImportProgress=error.localizedDescription
            }
        }
    }
    func importMainStagePatch(_ url:URL) {
        mainStageDeconstruction=nil
        guard !libraryImportBusy else{return}
        let access=url.startAccessingSecurityScopedResource();defer{if access{url.stopAccessingSecurityScopedResource()}}
        do {
            let directory=saveURL.deletingLastPathComponent().appendingPathComponent("MainStage Sources",isDirectory:true).appendingPathComponent(UUID().uuidString,isDirectory:true)
            var report=try MainStagePatch.retain(url,to:directory)
            report.sourceArchiveID=directory.lastPathComponent
            try publishMainStageReport(report,retainedRoot:directory.appendingPathComponent("Source.patch",isDirectory:true))
        }catch{mainStageImportReport=nil;libraryImportProgress=error.localizedDescription}
    }
    private func publishMainStageReport(_ report:MainStagePatch.Report,retainedRoot:URL)throws {
        let names=Set(report.channels.flatMap(\.instruments))
        var progress="Preserved \(report.channels.count) channel strips. Review original effects, mappings and routing before conversion. No sounds were added."
        do {
            if !names.isEmpty,!(try MainStagePatch.findSamplerInstruments(names,in:retainedRoot)).isEmpty {
                progress="Preflight complete. Review channel selection and conversion limitations, then choose Convert Included Instruments. No sounds have been added."
            }
        } catch {progress="Source retained. "+error.localizedDescription+" Choose a narrower instrument/sample folder before conversion."}
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        try encoder.encode(report).write(to:saveURL.deletingLastPathComponent().appendingPathComponent("mainstage-import-report.json"),options:.atomic)
        mainStageImportReport=report;mainStageSearches=[];mainStageEffectSelections=[:]
        mainStageOutcomes=report.channels.enumerated().map{MainStageChannelOutcome(id:$0.offset,name:$0.element.name,state:$0.element.isConvertible ? .pending:.unsupported,detail:$0.element.nativeInstrumentStatus)}
        mainStageChannelSelection=Set(report.channels.indices.filter{report.channels[$0].isConvertible})
        libraryImportProgress=progress
    }
    func inspectMainStageConcert(_ url:URL,createPatch:Bool=false) {
        guard !libraryImportBusy else{return}
        libraryImportBusy=true;libraryImportCancelRequested=false;mainStageConcertPreview=nil
        libraryImportProgress="Inspecting concert alternatives…"
        Task { @MainActor in
            let access=url.startAccessingSecurityScopedResource()
            defer{libraryImportBusy=false;if access{url.stopAccessingSecurityScopedResource()}}
            do {
                let inventory=try await Task.detached {try MainStageConcert.inspect(url)}.value
                try checkLibraryImportCancellation()
                let preview = ConcertPreview(source: url, inventory: inventory)
                mainStageConcertPreview = preview
                if createPatch {
                    importTaskGroups += 1
                    defer { importTaskGroups -= 1 }
                    let before = setlist.patches.count
                    var issues = inventory.entries.compactMap { entry in entry.issue.map { entry.name + " · " + $0 } }
                    for performance in inventory.performances {
                        guard !libraryImportCancelRequested, setlist.patches.count < 128 else { break }
                        let count = setlist.patches.count
                        libraryImportBusy = false
                        prepareMainStageConcert(performance.id, convertAfterDiscovery: true, createPatch: true, keepPreview: true)
                        await waitForImportStep()
                        if count == setlist.patches.count { issues.append(performance.name + " · " + (message ?? libraryImportProgress ?? "Unavailable")) }
                        message = nil
                    }
                    mainStageConcertPreview = nil
                    libraryImportProgress = (["Added \(setlist.patches.count - before) MainStage patches from this concert."] + issues).joined(separator: "\n")
                } else {
                    libraryImportProgress = "Choose a concert performance."
                }
            } catch {libraryImportProgress=error.localizedDescription}
        }
    }
    func prepareMainStageConcert(_ selection:String,locations:[MainStageDiscovery.Location]?=nil,installedAudioUnits:[ExternalAUIdentity]?=nil,convertAfterDiscovery:Bool=false,createPatch:Bool=false,keepPreview:Bool=false) {
        guard !libraryImportBusy,let preview=mainStageConcertPreview else{return}
        libraryImportBusy=true;libraryImportCancelRequested=false;mainStageDeconstruction=nil
        libraryImportProgress="Retaining concert and selected performance…"
        Task { @MainActor in
            let access=preview.source.startAccessingSecurityScopedResource()
            let archive=saveURL.deletingLastPathComponent().appendingPathComponent("MainStage Sources/"+UUID().uuidString,isDirectory:true)
            var published=false,handedOff=false
            defer {
                if !published {try? FileManager.default.removeItem(at:archive)}
                if !handedOff {libraryImportBusy=false}
                if access {preview.source.stopAccessingSecurityScopedResource()}
            }
            do {
                let prepared=try await MainStageConcert.prepare(preview.inventory,source:preview.source,selection:selection,to:archive,cancelled:{self.libraryImportCancelRequested})
                try checkLibraryImportCancellation()
                try publishMainStageReport(prepared.report,retainedRoot:prepared.source)
                published=true
                if !keepPreview { mainStageConcertPreview=nil }
                libraryImportBusy=false;handedOff=true
                discoverMainStageSources(preview.source,locations:locations,installedAudioUnits:installedAudioUnits,convertAfterDiscovery:convertAfterDiscovery,createPatch:createPatch)
            } catch {libraryImportProgress=error.localizedDescription}
        }
    }
    private func prepareMainStagePlan() throws -> PerformanceDeconstruction.Plan {
        guard let report=mainStageImportReport else{throw MainStagePatch.Failure.invalid("Import a MainStage patch first.")}
        let confirmed=Dictionary(uniqueKeysWithValues:mainStageOutcomes.filter{[.converted,.duplicate].contains($0.state) && $0.soundIDs.count==1}.map{($0.id,$0.soundIDs[0])})
        return try MainStagePatch.deconstruction(report,entries:librarySounds,confirmedEntries:confirmed)
    }
    func previewMainStageStrips() {
        do {mainStageDeconstruction=try prepareMainStagePlan()}
        catch {mainStageDeconstruction=nil;message=error.localizedDescription}
    }
    func assembleMainStageStrips(including selection:Set<String>?=nil,showConfirmation:Bool=true) {
        guard !patchLock,!libraryImportBusy,setlist.patches.count<128,let reviewed=mainStageDeconstruction else{return}
        do {
            let current=try prepareMainStagePlan()
            let baseline=try reviewed.removingSharedHallReview().removingSharedGraphReview()
            guard current.document==baseline.document,current.preparedLayers==baseline.preparedLayers else {
                mainStageDeconstruction=current
                throw MainStagePatch.Failure.invalid("The source or library changed. Review the updated strips before importing.")
            }
            let assembled=try reviewed.assemble(including:selection)
            setlist.patches.append(assembled)
            if showConfirmation || (!automaticImportInProgress && assembled.layers.contains(where: \.loaded)) { choose(setlist.patches.count - 1) }
            save()
            if showConfirmation && message == nil {
                message = "Imported independent strips. Unresolved instruments are silent placeholders."
            }
        } catch {message=error.localizedDescription}
    }
    var unresolvedImportedSources:[PerformanceDeconstruction.Source] {
        (patch.deconstruction?.sources ?? []).filter {source in
            source.destinationLayerID.map{id in patch.layers.contains{$0.id==id && !$0.loaded && $0.name==source.name}} ?? false
        }
    }
    func assembleConvertedMainStagePatch(readyOnly:Bool=false) {
        guard !patchLock,let report=mainStageImportReport,setlist.patches.count<128 else{return}
        do {
            let selected=readyOnly ? Set(mainStageOutcomes.filter{[.converted,.duplicate].contains($0.state)}.map(\.id)):nil
            var assembled=try MainStagePatch.assembledChannels(report,entries:librarySounds,selected:selected,confirmedEntries:Dictionary(uniqueKeysWithValues:mainStageOutcomes.filter{[.converted,.duplicate].contains($0.state) && $0.soundIDs.count==1}.map{($0.id,$0.soundIDs[0])}))
            if readyOnly {assembled.conversionNotes=Array(((assembled.conversionNotes ?? [])+mainStageOutcomes.filter{![.converted,.duplicate].contains($0.state)}.map{"Not included: \($0.name) · \($0.detail)"}).prefix(128)).map{String($0.prefix(2000))}}
            setlist.patches.append(assembled);choose(setlist.patches.count-1);save()
            message="Converted channels added as a new patch. Review Conversion Notes in Patch Settings before performing."
        }catch{message=error.localizedDescription}
    }
    @discardableResult
    func importSound(_ url:URL,index:Int,sampleRoot:URL?=nil)->Bool {
        guard let sound=importLibrarySound(url,sampleRoot:sampleRoot),
              let entry=librarySounds.last(where:{$0.sound == sound}) else{return false}
        // The library layer owns the translated rack, macros and MIDI program.
        // Reconstructing a bare ExternalSound here silently discarded processing.
        addLibrarySound(entry,index:index);return true
    }
    func importSamplerLibrary(_ folder: URL) {
        guard !libraryImportBusy else{message="A sound library import is already running.";return}
        libraryImportCancelRequested=false;libraryImportBusy=true
        Task { @MainActor in
            let access=folder.startAccessingSecurityScopedResource()
            defer{libraryImportBusy=false;if access{folder.stopAccessingSecurityScopedResource()}}
            do {
                let library=SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
                let original=try library.read()
                var entries=original,imported=0,skipped=0
                for url in try SoundLibrary.samplerPresets(in:folder) {
                    libraryImportProgress="Preparing sampler: "+url.lastPathComponent
                    await Task.yield();try checkLibraryImportCancellation()
                    let values=try url.resourceValues(forKeys:[.fileSizeKey])
                    guard (values.fileSize ?? Int.max)<=16_000_000 else{throw ExternalInstrumentError.unsupportedFormat}
                    let bytes=try Data(contentsOf:url)
                    guard bytes.count<=16_000_000 else{throw ExternalInstrumentError.unsupportedFormat}
                    let id="sampler-"+MainStagePatch.digest(bytes)
                    if entries.contains(where:{$0.id==id}){skipped+=1;continue}
                    let (sound,notes,layer)=try prepareLibrarySound(url,sampleRoot:folder)
                    let originalInstrument=try StageKeysSampler.retainOriginal(url,library:saveURL.deletingLastPathComponent())
                    entries.append(LibrarySound(id:id,name:sound.name,collection:"My Sounds",sound:sound,layer:layer,conversionNotes:notes,originalInstrument:originalInstrument))
                    imported+=1
                }
                try checkLibraryImportCancellation()
                try library.commitImport(entries,replacing:original);librarySounds=entries
                libraryImportProgress="Imported \(imported) sampler instruments; \(skipped) already present."
            }catch{libraryImportProgress="Import not committed: "+error.localizedDescription}
        }
    }
    #if os(macOS)
    func exportLibrarySound(_ entry: LibrarySound) {
        guard let sound = entry.sound, sound.kind == .samplerPreset else { return }
        let panel = NSOpenPanel(); panel.title = "Choose a folder for the exported sampler instrument"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard let self, response == .OK, let folder = panel.url else { return }
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            do {
                guard let rack = self.audio.externalRack else { throw ExternalInstrumentError.missingFile }
                let name = entry.name.replacingOccurrences(of: "/", with: "-")
                let preset = try SamplerInterchange.exportPreset(sound, libraryURL: rack.libraryURL, to: folder.appendingPathComponent(name + "-" + UUID().uuidString.prefix(8)))
                self.message = "Exported \(preset.path). Load Instrument.aupreset into Apple's AUSampler in MainStage. Keep the Samples folder with it; re-import after moving to relink paths."
            } catch { self.message = error.localizedDescription }
        }
    }
    #endif
    /// Save one layer as an independent library sound. The export always allocates
    /// a new identity, so later edits to this patch cannot change the saved copy and
    /// exporting the same sound again adds another entry instead of overwriting one.
    func saveSoundToLibrary(_ source: Layer, index: Int) -> Bool {
        do {
            var layer = source
            if layer.external?.kind == .audioUnit, let state = try audio.pluginStateData(channel:index,sound:layer.external) { layer.pluginState = state }
            var validation = Setlist(); validation.patches = [Patch(name: "Library Validation", layers: [layer], snapshots: [])]
            try validation.validate()
            let library = SoundLibrary(url: saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json"))
            let saved = try library.exportSound(layer,sharedProcessing:patch.effectiveSharedProcessing?.dependency(for:source.id))
            librarySounds = try library.read()
            refreshLibraryContent()
            return librarySounds.contains { $0.id == saved.id }
        } catch { message = error.localizedDescription; return false }
    }
    func addLibrarySound(_ entry: LibrarySound, index: Int) {
        do {try SoundLibrary.validate([entry])}catch{message="The saved sound or its shared effects are invalid; the current sound was retained.";return}
        guard patch.layers.indices.contains(index) else{return}
        if var layer = entry.layer {
            if layer.external==nil {layer.external=entry.sound};layer.id=patch.layers[index].id
            let graph=SharedProcessingGraphPlan.loadingPreset(entry.sharedProcessing,for:layer.id,into:patch.effectiveSharedProcessing)
            commitLayer(index,layer,sharedProcessing:graph,replaceSharedProcessing:true);return
        }
        if let sound = entry.sound { addExternal(sound, index: index); return }
        #if os(macOS)
        if let path = entry.hostPath, NSWorkspace.shared.open(URL(fileURLWithPath: path)) {
            addMIDIDestination(ExternalMIDIDestination(id: ExternalMIDIOutput.broadcastID, name: entry.name, endpoint: 0), index: index)
            message = "Select StageKeys to External App in MainStage and use MIDI channel \(patch.layers[index].midiOutputChannel + 1). Audio plays through MainStage."
        } else { message = "This preset requires MainStage and its installed instruments." }
        #else
        message = "This MainStage preset requires a Mac. Import a sampled version to play on this device."
        #endif
    }
    func addExternal(_ sound: ExternalSound, index: Int) {
        var l = Layer(name: sound.name, instrument: -1, gain: 0.65)
        l.id = patch.layers[index].id; l.external = sound;l.importedRack=sound.nativeSampler?.rack; commitLayer(index, l)
    }
    #if os(macOS)
    func openHostPatch(index: Int) {
        let panel = NSOpenPanel()
        panel.title = "Open a MainStage patch in its host"
        panel.allowedContentTypes = [UTType(filenameExtension: "patch") ?? .package]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            if NSWorkspace.shared.open(url) {
                let d = ExternalMIDIDestination(id: ExternalMIDIOutput.broadcastID, name: url.deletingPathExtension().lastPathComponent, endpoint: 0)
                self.addMIDIDestination(d, index: index)
                self.message = "In the host app, select ‘StageKeys to External App’ as the MIDI input and choose MIDI channel \(self.patch.layers[index].midiOutputChannel + 1). Configure audio in that host."
            } else { self.message = "Install MainStage to open this host patch. Use native patch import to translate supported instruments and processing." }
        }
    }
    #endif
    func addMIDIDestination(_ destination: ExternalMIDIDestination, index: Int) {
        var l = Layer(name: destination.name, instrument: -1, gain: 1)
        l.id = patch.layers[index].id; l.midiDestinationID = destination.id; commitLayer(index, l)
    }
    func save() {
        // Do not hide a damaged/future active library document by autosaving it.
        if let id=currentSetlistID {
            do {_ = try localSetlistLibrary().load(id:id)}
            catch {message="The active saved setlist could not be read. Restore its previous copy or explicitly replace it before saving. "+error.localizedDescription;refreshSetlists();return}
        }
        guard !sessionRecoveryRequired, !settingsRecoveryRequired else {
            message = "Automatic saves are blocked because saved session data could not be loaded. Recover the previous session in Settings; the original files remain untouched."
            return
        }
        midiEffectSaveWork?.cancel()
        midiEffectSaveWork = nil
        capturePluginStates()
        do { try setlist.validate(); try FileManager.default.createDirectory(at: saveURL.deletingLastPathComponent(), withIntermediateDirectories: true); if let legacyData {
                let backup = saveURL.deletingLastPathComponent().appendingPathComponent("setlist-v\(legacyVersion)-backup.json")
                if !FileManager.default.fileExists(atPath: backup.path) { try legacyData.write(to: backup, options: .atomic) }
                self.legacyData = nil
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(setlist)
            guard data.count <= 64_000_000 else { throw SetlistError.invalid }
            try RecoverableSessionFile.write(data, to: saveURL) { _ = try JSONDecoder().decode(Setlist.self, from: $0).upgraded() }
            currentSetlistID = try localSetlistLibrary().save(setlist,id:currentSetlistID).id
            refreshSetlists()
            let settings = SessionSettings(selectedPatchID:patch.id,activeSnapshotID:activeSnapshot,notesMode:notesMode,modWheel:modWheel,master: master, reverb: reverb, sharedHallReturn:sharedHallReturn, transition: transition, midiChannel: midiChannel, primarySourceID: primarySourceID, secondarySourceID: secondarySourceID, secondaryChannel: secondaryChannel, velocityMinimum: velocityMinimum, velocityMaximum: velocityMaximum, sourceNames: midiSourceNames, disableSilent: disableSilent, showRanges: showRanges, tonicGain: tonicGain, tonicBrightness: tonicBrightness, tonicShimmer: tonicShimmer, audioOutputUID: preferredAudioOutputUID, activeSetlistID: currentSetlistID,tonicSound:tonicSound,tonicVelocitySelector:tonicVelocitySelector,tonicTimbre:tonicTimbre,tonicLastRoot:tonicLastRoot,tonicCrossover:tonicCrossover,tonicVoicing:tonicVoicing,metronomeEnabled:metronome,audioBufferFrames:preferredBufferFrames.map{Int($0)},metronomeSettings:metronomeSettings,liveTempo:liveTempo,keyboardPlayable:keyboardPlayable,showPlayedNotes:showPlayedNotes,dynamicMIDIRanges:dynamicMIDIRanges,showSoundMeters:showSoundMeters,outputRoutingMode:outputRoutingMode)
            guard settings.validate() else { throw SetlistError.invalid }
            try RecoverableSessionFile.write(encoder.encode(settings), to: saveURL.deletingLastPathComponent().appendingPathComponent("settings.json")) {
                guard try JSONDecoder().decode(SessionSettings.self, from: $0).validate() else { throw SetlistError.invalid }
            } }
        catch { message = "Could not save: \(error.localizedDescription)" }
    }
    func recoverPreviousRatings() {
        do {
            soundRatings=try SoundRatingArchive.recover(saveURL.deletingLastPathComponent().appendingPathComponent("sound-ratings.json"))
            ratingsRecoveryRequired=false;message="Previous ratings restored; damaged bytes retained."
        } catch {message="Could not recover ratings: \(error.localizedDescription). Existing files were retained."}
    }
    func recoverPreviousFavorites() {
        do {
            soundFavorites=try SoundFavoriteArchive.recover(saveURL.deletingLastPathComponent().appendingPathComponent("sound-favorites.json"))
            favoritesRecoveryRequired=false;message="Previous favorites restored; damaged bytes retained."
        } catch {message="Could not recover favorites: \(error.localizedDescription). Existing files were retained."}
    }
    func recoverPreviousPresets() {
        do {
            effectPresets=try EffectPresetArchive.recover(saveURL.deletingLastPathComponent().appendingPathComponent("effect-presets.json"))
            presetsRecoveryRequired=false;message="Previous personal effect presets restored; damaged bytes retained. Active effects were not changed."
        } catch {message="Could not recover effect presets: \(error.localizedDescription). Existing files were retained."}
    }
    func recoverPreviousLibrary() {
        do {
            librarySounds=try SoundLibrary(url:saveURL.deletingLastPathComponent().appendingPathComponent("sound-library.json")).recoverPrevious()
            libraryRecoveryRequired=false;refreshLibraryContent()
            message="Previous sound catalog restored. Damaged catalog bytes were retained; samples and current patches were not changed."
        } catch {message="Could not recover the sound catalog: \(error.localizedDescription). Existing files were retained."}
    }
    func recoverPreviousSession() {
        do {
            if sessionRecoveryRequired {
                guard !sessionSavedByNewerVersion else {
                    message = "Recovering the previous session would replace a session saved by a newer StageKeys version. Update StageKeys to open it; nothing was changed."
                    return
                }
                let data = try RecoverableSessionFile.restore(saveURL) {
                    let candidate = try JSONDecoder().decode(Setlist.self, from: $0).upgraded()
                    // Validate live admission before publishing recovery bytes or
                    // releasing the currently working performance.
                    try prepareSetlistActivation(candidate)
                }
                let recovered = try JSONDecoder().decode(Setlist.self, from: data).upgraded()
                panic(); cancelAudition(); cancelTransition()
                setlist = recovered; selected = 0; activeSnapshot = nil; snapshotUndo = nil; currentSetlistID = nil
                sessionRecoveryRequired = false
                sessionSavedByNewerVersion = false
                refreshArchivedImportNames();refreshImportedLibraryNames()
                if started { applyPatch(); recallTonicPatch(); audio.clock(performedTempo, metronome) }
            }
            if settingsRecoveryRequired {
                _ = try RecoverableSessionFile.restore(saveURL.deletingLastPathComponent().appendingPathComponent("settings.json")) {
                    guard try JSONDecoder().decode(SessionSettings.self, from: $0).validate() else { throw SetlistError.invalid }
                }
                message = "Previous settings restored. Restart StageKeys to load them before making further edits."
            } else { message = "Previous session restored. The damaged file was retained alongside it." }
        } catch { message = "Recovery could not complete: \(error.localizedDescription). Original files remain preserved." }
    }
    private func localSetlistLibrary() throws -> SetlistLibrary { try SetlistLibrary(root: saveURL.deletingLastPathComponent().appendingPathComponent("Setlists")) }
    private var setlistRecentsURL: URL { saveURL.deletingLastPathComponent().appendingPathComponent("setlist-recents.json") }
    private func recordRecentSetlist(_ id: UUID) {
        let updated = SetlistRecents(ids: recentSetlistIDs).recording(id)
        recentSetlistIDs = updated.ids
        try? updated.write(to: setlistRecentsURL)
    }
    /// Forget one setlist in the last-opened order. The document itself is untouched.
    /// The published list changes only after the write succeeds, so a failed write
    /// stays visible and the action remains retryable.
    func removeRecentSetlist(_ id: UUID) {
        let updated = SetlistRecents(ids: recentSetlistIDs).removing(id)
        guard updated.ids != recentSetlistIDs else { return }
        do {
            try updated.write(to: setlistRecentsURL)
            recentSetlistIDs = updated.ids
        } catch {
            message = "Could not update the recently opened history: \(error.localizedDescription)"
        }
    }
    /// Forget the whole last-opened order. No setlist is renamed, moved or deleted.
    func clearRecentSetlists() {
        guard !recentSetlistIDs.isEmpty else { return }
        do {
            try SetlistRecents().write(to: setlistRecentsURL)
            recentSetlistIDs = []
        } catch {
            message = "Could not clear the recently opened history: \(error.localizedDescription)"
        }
    }
    #if DEBUG
    var debugBeforeSetlistListing: ((SetlistLibrary) -> Void)?
    #endif
    @discardableResult
    func refreshSetlists() -> Error? {
        do {
            let library = try localSetlistLibrary()
            #if DEBUG
            debugBeforeSetlistListing?(library)
            #endif
            let inventory = try library.list()
            savedSetlists = inventory.entries; setlistLibraryIssues = inventory.issues
            archivedSetlists = try library.listTrash().entries.filter { archived in !savedSetlists.contains(where: { $0.id == archived.originalID }) }
            recentSetlistIDs = SetlistRecents(ids: recentSetlistIDs).retaining(Set(savedSetlists.map(\.id))).ids
            return nil
        } catch { message = error.localizedDescription; return error }
    }
    private func preserveCurrentSetlist() throws {
        guard !sessionRecoveryRequired, !settingsRecoveryRequired else { throw SetlistLibraryError.recoveryRequired }
        cancelAudition(); capturePluginStates(); try setlist.validate()
        currentSetlistID = try localSetlistLibrary().save(setlist,id:currentSetlistID).id
    }
    /// Admission only; validate the recalled pad even when bypassed because
    /// recall still installs its saved sound. No graph or live intent is changed.
    private func preparePatchActivation(_ candidate: Patch) throws {
        try audio.preparePatchResources(candidate.layers)
        try audio.prepareSharedProcessingGraph(candidate.effectiveSharedProcessing,layers:candidate.layers)
        if let sound = candidate.tonicState?.sound {
            var layer = Layer.empty(); layer.external = sound
            try audio.prepareSoundChange(15, layer, revalidateResources: true)
            _ = try tonicEligibility(sound)
        }
    }
    private func prepareSetlistActivation(_ candidate: Setlist) throws {
        if started || audio.running {
            try preparePatchActivation(candidate.patches[0])
        }
    }
    func openLocalSetlist(_ id: UUID) {
        guard !patchLock else { message = "Unlock patches before changing setlists."; return }
        guard id != currentSetlistID else { return }
        do {
            let loaded = try localSetlistLibrary().load(id:id)
            try prepareSetlistActivation(loaded)
            try preserveCurrentSetlist()
            panic(); cancelTransition(); setlist = loaded; currentSetlistID = id; selected = 0; activeSnapshot = nil; snapshotUndo = nil
            refreshArchivedImportNames();refreshImportedLibraryNames()
            applyPatch(); recallTonicPatch(); audio.clock(performedTempo,metronome); save()
            recordRecentSetlist(id)
        } catch { message = error.localizedDescription }
    }
    func createLocalSetlist() {
        guard !patchLock else { message = "Unlock patches before changing setlists."; return }
        do {
            try preserveCurrentSetlist()
            var fresh = Setlist(); fresh.name = "New Setlist"; fresh.patches = [Patch(name:"New Patch",layers:(0..<15).map { _ in Layer.empty() },snapshots:[])]
            let id = try localSetlistLibrary().save(fresh).id
            panic(); cancelTransition(); setlist = fresh; currentSetlistID = id; selected = 0; activeSnapshot = nil; snapshotUndo = nil
            applyPatch(); recallTonicPatch(); audio.clock(performedTempo,metronome); save()
            recordRecentSetlist(id)
        } catch { message = error.localizedDescription }
    }
    func renameLocalSetlist(_ id: UUID, name: String) {
        do {
            if id == currentSetlistID {
                guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.count <= 200 else { throw SetlistLibraryError.name }
                setlist.name = name; save()
            } else { try localSetlistLibrary().rename(id:id,name:name); refreshSetlists() }
        } catch { message = error.localizedDescription }
    }
    func duplicateLocalSetlist(_ id: UUID) {
        do { if id == currentSetlistID { try preserveCurrentSetlist() }; _ = try localSetlistLibrary().duplicate(id:id); refreshSetlists() }
        catch { message = error.localizedDescription }
    }
    /// Save an independent local instance; never activate it or restart audio.
    @discardableResult
    func createLocalSetlistFromTemplate(_ id: UUID, name: String) -> UUID? {
        do {
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 200 else { throw SetlistLibraryError.name }
            let library = try localSetlistLibrary()
            if id == currentSetlistID { try preserveCurrentSetlist() }
            let copy = try library.duplicate(id: id, name: title)
            refreshSetlists()
            return copy.id
        } catch { message = error.localizedDescription; return nil }
    }
    /// Save the active patch as its own library document. This is an independent
    /// copy, not a link: it does not save, activate or restart audio, and it never
    /// changes the current setlist. Exporting again creates another document instead
    /// of overwriting the previous one; overwriting stays an explicit library action.
    @discardableResult
    func exportCurrentPatchToLibrary() -> UUID? {
        do {
            guard setlist.patches.indices.contains(selected) else { throw SetlistError.invalid }
            var exported = setlist.patches[selected]
            for (index, layer) in exported.layers.enumerated() where layer.external?.kind == .audioUnit {
                if audition?.patchID == exported.id && audition?.index == index { continue }
                if let state = try audio.pluginStateData(channel: index, sound: layer.external) {
                    exported.layers[index].pluginState = state
                }
            }
            let descriptor = try localSetlistLibrary().exportPatch(exported)
            let refreshError = refreshSetlists()
            let savedMessage = "Saved “\(descriptor.name)” as an independent patch in Setlists. The current setlist was not changed."
            message = savedMessage + (refreshError.map { " Could not refresh Setlists: \($0.localizedDescription)" } ?? "")
            return descriptor.id
        } catch {
            message = "Could not export this patch: \(error.localizedDescription)"
            return nil
        }
    }
    /// Export the current document or a saved copy as a portable package. This
    /// does not save, activate, or restart audio and never includes sample bytes.
    func prepareSetlistShare(id: UUID? = nil) -> (name: String, data: Data)? {
        do {
            let source: Setlist
            if let id, id != currentSetlistID { source = try localSetlistLibrary().load(id: id) }
            else { source = setlist }
            let package = try SetlistShare.make(source)
            return (package.content.setlist.name, try SetlistShare.encode(package))
        } catch {
            message = "Could not prepare this setlist share: \(error.localizedDescription)"
            return nil
        }
    }
    func prepareSetlistShareLink(id: UUID? = nil) -> URL? {
        do {
            let source: Setlist
            if let id, id != currentSetlistID { source = try localSetlistLibrary().load(id: id) }
            else { source = setlist }
            return try SetlistShareLink.url(for: SetlistShare.make(source))
        } catch {
            message = "Could not prepare this setlist link: \(error.localizedDescription)"
            return nil
        }
    }
    /// Read and validate a file before showing the import plan. Nothing is
    /// written and the current performance is untouched at this stage. Clear a
    /// previous plan first so a failed read cannot leave an older share active.
    func previewSetlistShare(_ url: URL) {
        pendingSetlistShare = nil
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do { try presentSetlistShare(SetlistShare.read(url)) }
        catch { message = "Could not import this setlist share: \(error.localizedDescription)" }
    }
    func previewSetlistShare(link: URL) {
        pendingSetlistShare = nil
        do { try presentSetlistShare(SetlistShareLink.package(from: link)) }
        catch { message = "Could not import this setlist link: \(error.localizedDescription)" }
    }
    func dismissSetlistShare() { pendingSetlistShare = nil }
    func completeSetlistShare(_ action: SetlistShareImportPlan.Action) {
        guard let plan = pendingSetlistShare else { return }
        do {
            switch action {
            case .saveToLibrary:
                _ = try SetlistShare.saveToLibrary(plan, library: try localSetlistLibrary())
                refreshSetlists()
                message = "Saved “\(plan.proposedName)” to Setlists. The current performance was not changed."
            case .saveAndLoad:
                guard !patchLock else { throw SetlistShareError.activationBlocked("Unlock patches before opening a shared setlist.") }
                guard !sessionRecoveryRequired, !settingsRecoveryRequired else {
                    throw SetlistShareError.activationBlocked("Recover the previous session in Settings before loading an imported setlist.")
                }
                guard plan.canActivate else { throw SetlistShareError.activationBlocked("Install the missing sounds or save this setlist to the library instead.") }
                let library = try localSetlistLibrary()
                try prepareSetlistActivation(plan.setlist)
                try preserveCurrentSetlist()
                let id = try SetlistShare.saveToLibrary(plan, library: library)
                panic(); cancelTransition(); setlist = plan.setlist; currentSetlistID = id; selected = 0; activeSnapshot = nil; snapshotUndo = nil
                refreshArchivedImportNames();refreshImportedLibraryNames()
                applyPatch(); recallTonicPatch(); audio.clock(performedTempo, metronome); save(); refreshSetlists()
                recordRecentSetlist(id)
            }
            pendingSetlistShare = nil
        } catch { message = "Could not import this setlist share: \(error.localizedDescription)" }
    }
    private func relocatedShowPreset(_ source: ExternalSound) -> ExternalSound? {
        guard source.kind == .samplerPreset, let key = source.fileName,
              LibrarySound.validPortablePresetAlias(key), let rack = audio.externalRack else { return nil }
        var matches: [String: ExternalSound] = [:]
        for entry in librarySounds where entry.portablePresetAliases?.contains(key) == true {
            guard let sound = entry.sound ?? entry.layer?.external, let name = sound.fileName,
                  sound.kind == .samplerPreset, rack.contentIssue(for: sound) == nil else { continue }
            matches[name] = sound
        }
        return matches.count == 1 ? matches.values.first : nil
    }
    private func presentSetlistShare(_ package: SetlistSharePackage) throws {
        let plan = try SetlistShare.preview(package, library: try localSetlistLibrary(), relocate: relocatedShowPreset) { [weak self] sound in
            guard let self else { return "StageKeys is not available." }
            if let rack = self.audio.externalRack {
                do { try rack.validateSound(sound); return nil }
                catch { return error.localizedDescription }
            }
            guard sound.kind == .audioUnit, let component = sound.component else {
                return "Start StageKeys audio to check this imported sound on this device."
            }
            #if os(iOS)
            let mobile = true
            #else
            let mobile = false
            #endif
            return ExternalAUCatalog.unavailableReason(for: component, installed: ExternalInstrumentRack.instruments(), isMobile: mobile)
        }
        pendingSetlistShare = plan
    }
    func archiveLocalSetlist(_ id: UUID) {
        guard id != currentSetlistID else { message = "Open another setlist before moving this one to Trash."; return }
        do {
            _ = try localSetlistLibrary().delete(id:id)
            removeRecentSetlist(id)
            refreshSetlists()
        } catch { message = error.localizedDescription }
    }
    func restoreLocalSetlist(_ token: UUID) {
        do { _ = try localSetlistLibrary().restore(token:token); refreshSetlists() } catch { message = error.localizedDescription }
    }
    /// Restore one saved document's validated previous copy. The copy is decoded
    /// and admitted before it replaces the damaged file, and the current performance
    /// is only replaced when the recovered document is the setlist being performed;
    /// otherwise the next autosave would write the damaged state back over it.
    func recoverPreviousSetlist(_ id: UUID) {
        // Restoring a document is a setlist change, so it follows the same lock as
        // opening one: the live performance must not be replaced while it is locked.
        guard !patchLock else { message = "Unlock patches before changing setlists."; return }
        do {
            let library = try localSetlistLibrary()
            // Decode and admit the candidate before the previous copy replaces the
            // damaged file. A rejected activation must leave the recoverable bytes
            // on disk instead of publishing a document the next autosave overwrites.
            let candidate = try library.previous(id: id)
            if id == currentSetlistID { try prepareSetlistActivation(candidate) }
            let descriptor = try library.recoverPrevious(id: id)
            refreshSetlists()
            guard id == currentSetlistID else {
                message = "Previous copy of \(descriptor.name) restored. The damaged file was retained; the current performance was not changed."
                return
            }
            // Clear the message before applying the patch so a synchronous graph
            // failure stays visible instead of being replaced by the success text.
            message = nil
            panic(); cancelTransition()
            // An audition captured from the outgoing document must end before the
            // recovered layers replace it: restoring it afterwards would treat the
            // recovered layer as the audition's original and write the live state
            // over the recovered plug-in state.
            cancelAudition()
            setlist = candidate; selected = 0; activeSnapshot = nil; snapshotUndo = nil
            refreshArchivedImportNames();refreshImportedLibraryNames()
            if started || audio.running {
                // Even a matching cached state must replace editor-mutated live
                // state. A nil source state gets a fresh default AU instance.
                applyPatch(forceAudioUnitReload:true); recallTonicPatch(); audio.clock(performedTempo, metronome)
            } else {audio.prepareOfflineEditing()}
            save()
            if message == nil { message = "Previous copy of \(descriptor.name) restored and opened. The damaged file was retained." }
        } catch {
            message = "Could not recover the previous setlist copy: \(error.localizedDescription). Existing files were retained."
        }
    }
    func load(_ url: URL) {
        guard !patchLock else { message = "Unlock patches before changing setlists."; return }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard (attributes[.size] as? NSNumber)?.intValue ?? 0 <= 64_000_000 else { throw SetlistError.invalid }
            let loaded = try JSONDecoder().decode(Setlist.self, from: Data(contentsOf: url)); let upgraded = try loaded.upgraded()
            try prepareSetlistActivation(upgraded)
            try preserveCurrentSetlist()
            panic(); cancelTransition(); setlist = upgraded; currentSetlistID = nil; selected = 0; activeSnapshot = nil; snapshotUndo = nil
            refreshArchivedImportNames();refreshImportedLibraryNames()
            applyPatch(); recallTonicPatch(); audio.clock(performedTempo,metronome); save()
        } catch { message = "Could not import: \(error.localizedDescription)" }
    }
    deinit { snapshotTimer?.invalidate(); notifications.forEach(NotificationCenter.default.removeObserver) }
}
struct SetlistFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var setlist: Setlist
    init(_ setlist: Setlist) { self.setlist = setlist }
    init(configuration: ReadConfiguration) throws { setlist = try JSONDecoder().decode(Setlist.self, from: configuration.file.regularFileContents ?? Data()).upgraded() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { try setlist.validate(); let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; let data = try encoder.encode(setlist); guard data.count <= 64_000_000 else { throw SetlistError.invalid }; return FileWrapper(regularFileWithContents: data) }
}
/// The document is already a sealed, checksummed package. Writing revalidates it
/// so a caller cannot hand the exporter arbitrary bytes under the share type.
struct SetlistShareFile: FileDocument {
    static var readableContentTypes: [UTType] { [.stageKeysSetlistShare] }
    static var writableContentTypes: [UTType] { [.stageKeysSetlistShare] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        let bytes = configuration.file.regularFileContents ?? Data()
        _ = try SetlistSharePackage.decode(bytes)
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        _ = try SetlistSharePackage.decode(data)
        return FileWrapper(regularFileWithContents: data)
    }
}
