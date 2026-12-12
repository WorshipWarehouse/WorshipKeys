import Foundation
import AVFoundation
import AudioToolbox
@main struct TonicPadTests {
    @MainActor
    static func main() async throws {
        let store=PerformanceStore();assert(store.librarySounds.isEmpty && store.tonicSound==nil)
        store.toggleTonic(7);assert(store.tonic==nil)
        store.setlist=TestFixtures.setlist()
        try store.audio.prepareOffline();store.start();assert(store.started,store.message ?? "Audio failed")
        for i in store.patch.layers.indices {store.setGain(i,0)}
        store.master=0.3;store.reverb=0;store.tonicGain=0.3
        store.selectTonicRoot(7);assert(store.tonic==nil && store.tonicLastRoot==7,"Key selection must not engage bypassed pad");store.toggleTonic(7);assert(store.tonic==nil && store.message != nil,"No pad may play without a user sound")
        store.message=nil;let fixture=TestFixtures.padSound();assert(store.tonicSoundEligibility(fixture)==nil,store.tonicSoundEligibility(fixture) ?? "");store.setTonicInstrument(fixture);store.toggleTonic(7);assert(store.tonic==7,store.message ?? "Pad did not start")
        let baselineSound=store.tonicSound,baselineSelector=store.tonicVelocitySelector,baselineTimbre=store.tonicTimbre
        store.auditionTonicInstrument(fixture);store.restoreTonicInstrument(baselineSound,velocitySelector:baselineSelector,timbre:baselineTimbre)
        assert(!store.tonicSoundLoading && store.tonicSound==baselineSound && store.tonicVelocitySelector==baselineSelector && store.tonicTimbre==baselineTimbre,"Cancel must finish loading and restore the prior Tonic Pad sound and selector")
        store.selectTonicRoot(7);assert(store.tonic==7,"Repeated root selection must not stop the pad")
        var energy:Double=0
        for _ in 0..<100 {let buffer=try store.audio.offlineBlock();for i in 0..<Int(buffer.frameLength){let v=buffer.floatChannelData![0][i];assert(v.isFinite);energy+=Double(v*v)}}
        assert(energy>0.001,"Explicit synthetic pad must be audible")
        store.tonicShimmer=0.7;assert(store.tonic==7,"Changing shimmer must not stop/retrigger tonic selection")
        let invalidTonic=ExternalSound(kind:.audioUnit,name:"Unsupported AU",component:ExternalAUIdentity(type:0x61756d75,subtype:1,manufacturer:1,name:"Unsupported AU"))
        assert(store.tonicSoundEligibility(invalidTonic) != nil,"Audio Units and unsupported maps must be rejected for Tonic Pad selection")
        let missingPreset=ExternalSound(kind:.samplerPreset,name:"Missing preset",fileName:"missing.auk")
        assert(store.tonicSoundEligibility(missingPreset) != nil,"A missing library instrument must be rejected with an eligibility reason")
        for _ in 0..<50 {let buffer=try store.audio.offlineBlock();for i in 0..<Int(buffer.frameLength){assert(buffer.floatChannelData![0][i].isFinite)}}
        store.toggleTonic(7);assert(store.tonic==nil && store.tonicLastRoot==7)
        store.toggleTonic(store.tonicLastRoot);assert(store.tonic==7)
        store.toggleTonicPatchLock();assert(store.tonicLocked)
        let saved=store.patch.tonicState!
        store.tonicBrightness=0.2;store.selectTonicRoot(2)
        let first=store.selected;let next=(first+1)%store.setlist.patches.count
        store.choose(next);assert(store.tonic==2,"Unlocked patch must let the pad continue")
        store.choose(first);assert(store.tonic==7 && store.tonicBrightness==saved.brightness,"Patch Lock must recall its saved state")
        let decodedPatch=try JSONDecoder().decode(Patch.self,from:JSONEncoder().encode(store.patch));assert(decodedPatch.tonicState==saved)
        store.toggleTonicPatchLock();assert(!store.tonicLocked)
        store.toggleTonic(7);store.selectTonicRoot(5);store.toggleTonicPatchLock()
        store.choose(next);store.toggleTonic(2);store.choose(first)
        assert(store.tonic==nil && store.tonicLastRoot==5,"Patch recall must restore selected key and bypass independently")
        store.toggleTonicPatchLock();store.toggleTonic(7)
        let settings=SessionSettings(tonicTimbre:11,tonicLastRoot:7,tonicLocked:true)
        assert(settings.validate());let restored=try JSONDecoder().decode(SessionSettings.self,from:JSONEncoder().encode(settings));assert(restored.tonicTimbre==11 && restored.tonicLastRoot==7 && restored.tonicLocked==true)
        if let source=ProcessInfo.processInfo.environment["STAGEKEYS_TONIC_FIXTURE"],let samples=ProcessInfo.processInfo.environment["STAGEKEYS_TONIC_ROOT"] {
            store.importTonicInstrument(URL(fileURLWithPath:source),samples:URL(fileURLWithPath:samples))
            assert(store.message==nil,store.message ?? "")
            assert(store.tonicVelocitySelector && store.tonicNames.count==12 && store.tonicSound?.fileName != nil,store.message ?? "Native tonic failed")
            store.tonicShimmer=0
            for timbre in 0..<12 {
                store.tonicTimbre=timbre
                var energy:Double=0
                for _ in 0..<100 {let buffer=try store.audio.offlineBlock();for i in 0..<Int(buffer.frameLength){let v=buffer.floatChannelData![0][i];assert(v.isFinite);energy+=Double(v*v)}}
                assert(energy>0.00000001,"Native tonic timbre \(timbre+1) must select its original zone")
            }
            let originalSound=store.tonicSound,originalTimbre=store.tonicTimbre
            store.toggleTonicPatchLock();assert(store.patch.tonicState?.sound==originalSound && store.patch.tonicState?.velocitySelector==true,"Patch lock must capture selected sampler and selector mode")
            store.choose(next);for i in store.patch.layers.indices {store.setGain(i,0)}
            var continued:Double=0
            for _ in 0..<100 {let buffer=try store.audio.offlineBlock();for i in 0..<Int(buffer.frameLength){let v=buffer.floatChannelData![0][i];continued+=Double(v*v)}}
            assert(continued>0.00000001,"Imported tonic must still produce audio after selecting an unlocked patch")
            store.choose(first);assert(store.tonicSound==originalSound && store.tonicVelocitySelector && store.tonicTimbre==originalTimbre,"Patch lock recall must restore the selected sampler mode")
            print("PASS: all twelve original tonic velocity-selected timbres render through production Store routing")
        }
        store.panic();assert(store.tonic==nil)
        try await testPadPack(store)
        print("PASS: no empty-pad sound, explicit synthetic tonic audio, same-key selection, power key memory, stable shimmer and settings persistence")
    }

    @MainActor
    private static func testPadPack(_ store: PerformanceStore) async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let folder = root.appendingPathComponent("Generated Pad Pack", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let previous = store.tonicSound
        let entries = store.librarySounds
        store.message = nil
        await store.importTonicPadPack(folder)
        assert(store.tonicSound == previous && store.librarySounds == entries)
        assert(store.message?.contains("Missing pad recordings") == true)

        assert(TonicPadPack.pitchClass(fileName: "Backdrop - D♭.wav") == 1)
        assert(TonicPadPack.pitchClass(fileName: "Backdrop_EB.wav") == 3)
        assert(TonicPadPack.pitchClass(fileName: "Backdrop F#m.mp3") == nil)
        let rate = 48_000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let frames: AVAudioFrameCount = 24_000
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for (key, name) in TonicPadPack.keys.enumerated() {
            let frequency = key == 7 ? 340.0 : 220.0
            for frame in 0..<Int(frames) {
                buffer.floatChannelData![0][frame] = 0.25 * Float(sin(2 * .pi * frequency * Double(frame) / rate))
            }
            let compressed = key == 1
            let url = folder.appendingPathComponent("Generated - " + name + (compressed ? ".m4a" : ".wav"))
            let settings: [String: Any] = compressed
                ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1]
                : format.settings
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
        let originalWave = folder.appendingPathComponent("Generated - C.wav")
        let originalBytes = try Data(contentsOf: originalWave)
        let duplicate = folder.appendingPathComponent("Duplicate - Db.wav")
        try fm.copyItem(at: originalWave, to: duplicate)
        store.message = nil
        await store.importTonicPadPack(folder)
        assert(store.tonicSound == previous && store.librarySounds == entries)
        assert(store.message?.contains("More than one") == true)
        try fm.removeItem(at: duplicate)

        store.message = nil
        await store.importTonicPadPack(folder)
        assert(!store.libraryImportBusy && store.tonicSound == previous)
        assert(store.message?.hasPrefix("Imported") == true, store.message ?? "Pack import did not report success")
        assert(store.librarySounds.count == entries.count + 1)
        let catalog = SoundLibrary(url: root.appendingPathComponent("sound-library.json"))
        let persisted = try catalog.read()
        let pack = persisted.last?.sound
        assert(pack?.name == folder.lastPathComponent)
        let installed = pack!
        let library = store.audio.externalRack!.libraryURL
        let map = try StageKeysSampler.map(installed, library: library)
        assert(map.sampleCount == 12 && StageKeysSampler.tonicVelocitySelector(map) == false)
        assert(Set(map.zones.map(\.root)) == Set(36...47))
        assert(map.zones.allSatisfy { $0.low == $0.high && $0.low == $0.root && $0.looped })
        let files = library.appendingPathComponent(URL(fileURLWithPath: installed.fileName!).deletingPathExtension().lastPathComponent + "-samples")
        let managedWave = try Data(contentsOf: files.appendingPathComponent("0.wav"))
        let retainedWave = try Data(contentsOf: originalWave)
        assert(managedWave == originalBytes && retainedWave == originalBytes)
        let decoded = try AVAudioFile(forReading: files.appendingPathComponent("1.caf"))
        assert(decoded.length > 12_000 && decoded.processingFormat.sampleRate == rate)
        assert(tryNoStageFolders(in: library))

        store.setTonicInstrument(installed)
        assert(store.tonicSound == installed, store.message ?? "Could not select the pack")
        store.tonicShimmer = 0
        store.tonicBrightness = 1
        store.toggleTonic(0)

        func render(_ blocks: Int) throws -> [Float] {
            var samples: [Float] = []
            for _ in 0..<blocks {
                let pcm = try store.audio.offlineBlock()
                samples += UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength))
            }
            assert(samples.allSatisfy(\.isFinite))
            return samples
        }
        func amplitude(_ x: [Float], frequency: Double) -> Double {
            var real = 0.0, imaginary = 0.0
            for (frame, sample) in x.enumerated() {
                let phase = 2 * Double.pi * frequency * Double(frame) / rate
                real += Double(sample) * cos(phase)
                imaginary += Double(sample) * sin(phase)
            }
            return hypot(real, imaginary) / Double(x.count)
        }
        _ = try render(75) // Hold beyond the length of the original recording.
        let c = try render(12)
        let cLevel = amplitude(c, frequency: 220)
        assert(cLevel > 0.001 && amplitude(c, frequency: 340) < cLevel * 0.12, "C must still play its own loop after the first wrap")

        store.selectTonicRoot(7)
        let overlap = try render(12)
        assert(amplitude(overlap, frequency: 220) > cLevel * 0.05, "The previous root should release under the incoming root")
        assert(amplitude(overlap, frequency: 340) > cLevel * 0.05, "The incoming root should start during the release")
        _ = try render(75)
        let g = try render(12)
        let gLevel = amplitude(g, frequency: 340)
        assert(gLevel > 0.001 && amplitude(g, frequency: 220) < gLevel * 0.12, "G must use its own recording and retire C")
        store.panic()
        _ = try render(75)
        let quiet = try render(12)
        assert(quiet.allSatisfy { abs($0) < 0.00001 }, "Panic must clear the imported pad")
        print("PASS: twelve-key folder import, decoded M4A, looped original pitch, root overlap, and Panic")
    }

    private static func tryNoStageFolders(in library: URL) -> Bool {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: library.path) else { return false }
        return files.allSatisfy { !$0.hasPrefix(".tonic-") }
    }
}
