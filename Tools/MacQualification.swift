import Foundation
import AVFoundation
import Darwin
import CoreMIDI
import AudioToolbox

/// Optimized diagnostic client of the real app graph. It never starts hardware
/// audio, changes device preferences, or reads the user's library/session.
@main struct MacQualification {
    struct Configuration: Codable {
        let durationSeconds: Double
        let blockFrames: UInt32
        let layers: Int
        let polyphony: Int
        let tonic: Bool
        let effects: Bool
        let wallPaced: Bool
        let recoveryIntervalSeconds: Double
        let reportIntervalSeconds: Double
        let maximumRSSBytes: UInt64
        let maximumRSSGrowthBytes: UInt64
        let maximumAdjacentJump: Float
        let maximumReleaseRMS: Double
        let minimumSignalRMS: Double
        let maximumRenderP99Ratio: Double
        let maximumAverageCPUPercent: Double
        let maximumControlGapSeconds: Double
        var valid: Bool {
            durationSeconds.isFinite && (1...86400).contains(durationSeconds) &&
            [128,256,512].contains(blockFrames) && (1...15).contains(layers) && (1...8).contains(polyphony) &&
            recoveryIntervalSeconds.isFinite && recoveryIntervalSeconds>=0 &&
            reportIntervalSeconds.isFinite && (1...300).contains(reportIntervalSeconds) &&
            maximumRSSBytes>0 && maximumRSSGrowthBytes>0 && maximumAdjacentJump.isFinite && maximumAdjacentJump>0 &&
            maximumReleaseRMS.isFinite && maximumReleaseRMS>0 && minimumSignalRMS.isFinite && minimumSignalRMS>0 &&
            maximumRenderP99Ratio.isFinite && maximumRenderP99Ratio>0 && maximumAverageCPUPercent.isFinite && maximumAverageCPUPercent>0 && maximumControlGapSeconds.isFinite && maximumControlGapSeconds>0
        }
    }
    static func fail(_ text: String) -> NSError { NSError(domain:"UWKQualification",code:1,userInfo:[NSLocalizedDescriptionKey:text]) }
    static func emit(_ value:[String:Any],to file:FileHandle)throws {
        var bytes=try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]);bytes.append(10)
        try file.write(contentsOf:bytes);try file.synchronize()
    }
    static func resident() -> UInt64? {
        var info=mach_task_basic_info(),count=mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size/MemoryLayout<natural_t>.size)
        let code=withUnsafeMutablePointer(to:&info) {pointer in
            pointer.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {
                task_info(mach_task_self_,task_flavor_t(MACH_TASK_BASIC_INFO),$0,&count)
            }
        }
        return code==KERN_SUCCESS ? info.resident_size:nil
    }
    static func cpuSeconds()->Double? {
        var value=rusage()
        guard getrusage(RUSAGE_SELF,&value)==0 else{return nil}
        return Double(value.ru_utime.tv_sec+value.ru_stime.tv_sec)+Double(value.ru_utime.tv_usec+value.ru_stime.tv_usec)/1e6
    }
    static func lifetimePeakRSS()->UInt64? {
        var value=rusage();guard getrusage(RUSAGE_SELF,&value)==0,value.ru_maxrss>=0 else{return nil}
        return UInt64(value.ru_maxrss) // Darwin reports bytes, unlike Linux.
    }
    static func fixture(_ folder:URL)throws->(ExternalSound,String) {
        let wave=folder.appendingPathComponent("Generated integer-cycle tone.wav")
        let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
        let pcm=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:48000)!;pcm.frameLength=48000
        for frame in 0..<48000 {pcm.floatChannelData![0][frame]=0.12*sin(Float(frame)*2 * .pi*256/48000)}
        do {let file=try AVAudioFile(forWriting:wave,settings:format.settings);try file.write(from:pcm)}
        let unit=AVAudioUnitSampler();try unit.loadAudioFiles(at:[wave])
        guard var state=unit.auAudioUnit.fullStateForDocument,var instrument=state["Instrument"] as? [String:Any],
              var layer=(instrument["Layers"] as? [[String:Any]])?.first,
              var zone=(layer["Zones"] as? [[String:Any]])?.first else{throw fail("Cannot create generated fixture")}
        zone["root key"]=60;zone["min key"]=0;zone["max key"]=127;zone["min vel"]=1;zone["max vel"]=127
        zone["loop enabled"]=true;zone["loop start"]=0;zone["loop end"]=47999
        layer["Zones"]=[zone]
        EXSNative.applyEnvelope(.init(attack:0.01,lowVelocityAttack:0.01,decay:1,sustain:1,release:0.05),group:Array(repeating:UInt8(0),count:120),to:&layer)
        instrument["Layers"]=[layer];state["Instrument"]=instrument
        let name="Generated qualification.aupreset"
        try PropertyListSerialization.data(fromPropertyList:state,format:.xml,options:0).write(to:folder.appendingPathComponent(name))
        return (ExternalSound(kind:.samplerPreset,name:"Generated qualification",fileName:name),try AssetDigest.sha256(wave))
    }
    static func main() {
        do {try run()}
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8))
            exit(1)
        }
    }
    static func run() throws {
        guard CommandLine.arguments.count>=2 else{throw fail("Use inventory or run CONFIG OUTPUT")}
        if CommandLine.arguments[1]=="inventory" {
            let routes=try AudioDeviceController.availableOutputs().map { ["name":$0.name,"channels":$0.channels] as [String:Any] }
            let output:[String:Any]=["schemaVersion":1,"scope":"read-only output enumeration; no rig qualified","outputs":routes,"connectedMIDISourceCount":MIDIGetNumberOfSources()]
            print(String(decoding:try JSONSerialization.data(withJSONObject:output,options:[.sortedKeys]),as:UTF8.self));return
        }
        guard CommandLine.arguments.count==4,CommandLine.arguments[1]=="run" else{throw fail("Use run CONFIG OUTPUT")}
        let config=try JSONDecoder().decode(Configuration.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
        guard config.valid else{throw fail("Invalid predeclared qualification configuration")}
        let out=URL(fileURLWithPath:CommandLine.arguments[3],isDirectory:true)
        let data=out.appendingPathComponent("data",isDirectory:true)
        guard ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]==data.path else{throw fail("Isolated data directory must match output/data")}
        try FileManager.default.createDirectory(at:data,withIntermediateDirectories:true)
        let library=data.appendingPathComponent("Imported Sounds",isDirectory:true)
        try FileManager.default.createDirectory(at:library,withIntermediateDirectories:true)
        let (sound,fixtureHash)=try fixture(library)
        let journal=out.appendingPathComponent("journal.jsonl")
        guard FileManager.default.createFile(atPath:journal.path,contents:nil) else{throw fail("Cannot create journal")}
        let log=try FileHandle(forWritingTo:journal);defer{try? log.close()}
        let audio=AudioController();defer{audio.stop()}
        var description=AudioComponentDescription(componentType:kAudioUnitType_MusicDevice,componentSubType:kAudioUnitSubType_Sampler,componentManufacturer:kAudioUnitManufacturer_Apple,componentFlags:0,componentFlagsMask:0)
        var samplerVersion:UInt32=0
        let versionStatus=AudioComponentFindNext(nil,&description).map {AudioComponentGetVersion($0,&samplerVersion)}
        var errors=0;audio.onError={_ in errors += 1}
        try audio.prepareOffline(maximumFrames:config.blockFrames)
        var layers:[Layer]=[]
        for channel in 0..<config.layers {
            var layer=Layer(name:"Generated slot \(channel+1)",instrument:-1,gain:0.45/Float(config.layers))
            layer.external=sound;layer.channelSettings.compressorEnabled=config.effects
            layer.channelSettings.equalizer[3].gain = config.effects ? -2:0
            if config.effects {
                for (slot,kind) in [1,3,9].enumerated() {layer.effects[slot]=AudioEffect.factoryDefault(kind:kind);layer.effects[slot].enabled=true}
            }
            guard audio.configure(channel,layer) else{throw fail("A declared layer was not admitted")}
            layers.append(layer)
        }
        if config.tonic {
            var layer=Layer(name:"Legacy tonic slot",instrument:-1,gain:0.08);layer.external=sound
            guard audio.configure(15,layer) else{throw fail("Tonic slot was not admitted")}
        }
        audio.master(0.7);audio.space(0);audio.clock(120,false)
        let midi=MIDIFXProcessor(automaticallySchedule:false)
        var program=MIDIProgram(kind:.arpeggiator);program.style = .chord;program.subdivision=0.25;program.gate=0.8
        for channel in 0..<config.layers {midi.configure(channel:channel,program:program,tempo:120)}
        midi.onNoteAt={channel,key,pitch,velocity,source,_ in audio.noteOn(key:key,pitch:pitch,instrument:-1,layer:channel,velocity:velocity,sourceID:source)}
        midi.onOffAt={channel,key,force,_ in audio.noteOff(key:key,channel:channel,force:force)}
        func notes() {
            for channel in 0..<config.layers {for key in 0..<config.polyphony {
                midi.noteOn(channel:channel,key:1000+key,pitch:48+key*3,velocity:0.7,sourceID:1)
            }}
            if config.tonic {audio.noteOn(key:100000,pitch:36,instrument:-1,layer:15,velocity:0.5)}
        }
        notes()
        let rack=audio.externalRack!,nodes=rack.debugOwnedNodeCount
        let clock=ContinuousClock()
        let baselineRSS=resident(),start=clock.now,cpuStart=cpuSeconds()
        func wallElapsed()->Double {
            let value=start.duration(to:clock.now).components
            return Double(value.seconds)+Double(value.attoseconds)/1e18
        }
        var lastControlTime=0.0
        var frames:Int64=0,blocks=0,invalid:UInt64=0,overloads:UInt64=0,jumps:UInt64=0,peak:Float=0,previous:Float=0,jumpPeak=0.0
        var histogram=[UInt64](repeating:0,count:10001),worst=0.0,overBudget:UInt64=0
        var energy=0.0
        var nextResourceCheck=0.0
        var nextReport=0.0,nextRecovery=config.recoveryIntervalSeconds,recoveries=0,nodeGrowth=false
        var rssPeak=baselineRSS ?? 0
        let maximumFrames=Int64((config.durationSeconds*48000).rounded())
        try emit(["event":"start","scope":"offline production graph; not hardware latency/underruns","sampleRate":48000,
                  "fixtureSHA256":fixtureHash,"ownedNodes":nodes,"legacyTonicSources":config.tonic ? 1:0],to:log)
        while frames<maximumFrames {
            try autoreleasepool {
                let now=wallElapsed()
                if now-lastControlTime>config.maximumControlGapSeconds {
                    try emit(["event":"control_gap_exceeded","seconds":now-lastControlTime],to:log)
                    throw fail("Control clock gap exceeded; interrupted/slept run is not a completed soak")
                }
                lastControlTime=now
                let sampleTime=Double(frames)/48000
                midi.advance(to:sampleTime)
                if nextRecovery>0 && sampleTime>=nextRecovery {
                    midi.panic();audio.panic();audio.stop();try audio.start();notes()
                    recoveries += 1;nextRecovery += config.recoveryIntervalSeconds
                }
                let count=UInt32(min(Int64(config.blockFrames),maximumFrames-frames))
                let before=DispatchTime.now().uptimeNanoseconds
                let buffer=try audio.offlineBlock(frames:count)
                let elapsed=Double(DispatchTime.now().uptimeNanoseconds-before)/1e6
                worst=max(worst,elapsed);histogram[min(10000,Int(elapsed*100))] += 1
                if elapsed>Double(count)/48 {overBudget += 1}
                guard buffer.frameLength==count else{throw fail("Short offline render")}
                for frame in 0..<Int(count) {for channel in 0..<2 {
                    let value=buffer.floatChannelData![channel][frame]
                    if !value.isFinite {invalid += 1;continue}
                    energy += Double(value)*Double(value)
                    peak=max(peak,abs(value));if abs(value)>=1 {overloads += 1}
                    if channel==0 {
                        let delta=abs(Double(value)-Double(previous));jumpPeak=max(jumpPeak,delta)
                        if delta>Double(config.maximumAdjacentJump) {jumps += 1};previous=value
                    }
                }}
                frames += Int64(count);blocks += 1
                let elapsedWall=wallElapsed()
                if elapsedWall>=nextResourceCheck {
                    let currentRSS=resident();rssPeak=max(rssPeak,currentRSS ?? 0)
                    let currentGrowth=baselineRSS.map {rssPeak>$0 ? rssPeak-$0:0}
                    if currentRSS==nil || max(rssPeak,lifetimePeakRSS() ?? 0)>config.maximumRSSBytes || (currentGrowth ?? UInt64.max)>config.maximumRSSGrowthBytes {
                        try emit(["event":"resource_budget_exceeded","wallSeconds":elapsedWall,"rssObservedPeakBytes":rssPeak],to:log)
                        throw fail("Observed resource budget exceeded; stopped before completing duration")
                    }
                    nextResourceCheck=elapsedWall+1
                }
                if elapsedWall>=nextReport {
                    let rss=resident();rssPeak=max(rssPeak,rss ?? 0)
                    nodeGrowth = nodeGrowth || rack.debugOwnedNodeCount != nodes
                    try emit(["event":"checkpoint","wallSeconds":elapsedWall,"sampleSeconds":Double(frames)/48000,
                              "blocks":blocks,"rssBytes":rss.map {NSNumber(value:$0)} ?? NSNull(),"cpuSeconds":cpuSeconds().map {NSNumber(value:$0)} ?? NSNull(),
                              "invalidSamples":invalid,"overloads":overloads,"ownedNodes":rack.debugOwnedNodeCount,"recoveries":recoveries],to:log)
                    nextReport=elapsedWall+config.reportIntervalSeconds
                }
                if config.wallPaced {
                    let wait=Double(frames)/48000-(wallElapsed())
                    if wait>0 {Thread.sleep(forTimeInterval:min(wait,0.05))}
                }
            }
        }
        midi.panic();audio.panic()
        for _ in 0..<Int(48000/config.blockFrames*2) {_ = try audio.offlineBlock(frames:config.blockFrames)}
        var releaseEnergy=0.0,releaseFrames=0
        for _ in 0..<20 {
            let buffer=try audio.offlineBlock(frames:config.blockFrames)
            for i in 0..<Int(buffer.frameLength) {let v=buffer.floatChannelData![0][i];guard v.isFinite else{throw fail("Invalid release audio")};releaseEnergy += Double(v)*Double(v);releaseFrames += 1}
        }
        let releaseRMS=sqrt(releaseEnergy/Double(releaseFrames))
        let wall=wallElapsed(),rssEnd=resident();rssPeak=max(rssPeak,rssEnd ?? 0)
        let growth=baselineRSS.map {rssPeak>$0 ? rssPeak-$0:0}
        let noteOwners=(0..<16).reduce(0) {$0+rack.debugNoteIntentCount($1)}
        var failures:[String]=[]
        if invalid>0 {failures.append("non-finite audio")};if overloads>0 {failures.append("overload samples")}
        if jumps>0 {failures.append("adjacent-sample threshold exceeded (heuristic, not click qualification)")}
        if errors>0 {failures.append("audio control errors")};if nodeGrowth {failures.append("owned graph node count changed")}
        if noteOwners>0 || midi.nextDeadline != nil || releaseRMS>config.maximumReleaseRMS {failures.append("release/ownership did not settle")}
        if baselineRSS==nil || rssEnd==nil {failures.append("RSS unavailable")}
        if max(rssPeak,lifetimePeakRSS() ?? 0)>config.maximumRSSBytes {failures.append("RSS ceiling exceeded")}
        if cpuStart==nil || cpuSeconds()==nil {failures.append("CPU accounting unavailable")}
        let signalRMS=sqrt(energy/Double(frames*2))
        if signalRMS<config.minimumSignalRMS {failures.append("declared workload rendered insufficient signal")}
        if config.wallPaced && wall+Double(config.blockFrames)/48000<config.durationSeconds {failures.append("wall-paced duration was not reached")}
        if let growth,growth>config.maximumRSSGrowthBytes {failures.append("RSS growth ceiling exceeded")}
        func percentile(_ fraction:Double)->Double {
            let target=UInt64(ceil(Double(blocks)*fraction));var sum:UInt64=0
            for (index,count) in histogram.enumerated() {sum += count;if sum>=target{return index==10000 ? worst:Double(index+1)/100}}
            return worst
        }
        if percentile(0.99)>Double(config.blockFrames)/48*config.maximumRenderP99Ratio {
            failures.append("offline p99 render-cost budget exceeded; not a hardware underrun measurement")
        }
        let cpuUsed=cpuSeconds().flatMap {end in cpuStart.map {end-$0}}
        let cpuPercent=cpuUsed.map {$0/wall*100}
        if let cpuPercent,cpuPercent>config.maximumAverageCPUPercent {failures.append("average process CPU budget exceeded")}
        let result:[String:Any]=["schemaVersion":1,"mode":"offline","hardwareQualified":false,"status":failures.isEmpty ? "passed_declared_offline_checks":"failed",
            "wallSeconds":wall,"sampleSeconds":Double(frames)/48000,"wallPaced":config.wallPaced,"blocks":blocks,
            "renderCostMilliseconds":["p50UpperBound":percentile(0.5),"p95UpperBound":percentile(0.95),"p99UpperBound":percentile(0.99),"worst":worst],
            "offlineBlocksOverNominalDuration":overBudget,"hardwareUnderruns":NSNull(),"wiredLatencyMilliseconds":NSNull(),"audibleClicks":NSNull(),
            "invalidSamples":invalid,"overloadSamples":overloads,"peak":peak,"maximumAdjacentJump":jumpPeak,"adjacentJumpThresholdCount":jumps,
            "rssBaselineBytes":baselineRSS.map {NSNumber(value:$0)} ?? NSNull(),"rssObservedPeakBytes":rssPeak,"processLifetimePeakRSSBytes":lifetimePeakRSS().map {NSNumber(value:$0)} ?? NSNull(),"rssGrowthBytes":growth.map {NSNumber(value:$0)} ?? NSNull(),
            "processCPUSeconds":cpuUsed.map {NSNumber(value:$0)} ?? NSNull(),"averageProcessCPUPercent":cpuPercent.map {NSNumber(value:$0)} ?? NSNull(),
            "appleSamplerComponentVersion":versionStatus==noErr ? NSNumber(value:samplerVersion):NSNull(),
            "recoveries":recoveries,"pendingNoteOwners":noteOwners,"releaseRMS":releaseRMS,"signalRMS":signalRMS,"failures":failures]
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:out.appendingPathComponent("result.json"),options:.atomic)
        try emit(["event":"finished","status":result["status"]!,"failures":failures],to:log)
        if !failures.isEmpty {throw fail(failures.joined(separator:"; "))}
    }
}
