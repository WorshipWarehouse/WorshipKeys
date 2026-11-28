import AVFoundation
import Foundation

@main struct FlexOutputRenderTests {
    static func main() throws {
        #if os(macOS)
        assert(FlexOutputLayout(mode: .perSound, channels: 2) == nil)
        assert(FlexOutputLayout(mode: .stereo, channels: 3) == nil)
        assert(FlexOutputLayout(mode: .perSound, channels: 7)?.keysPairs.map(\.index) == [0, 2])
        let saved = SessionSettings(outputRoutingMode: .perSound)
        let restored = try JSONDecoder().decode(SessionSettings.self, from: JSONEncoder().encode(saved))
        assert(restored.outputRoutingMode == .perSound)

        for (mode, channels, keyOutputs, padOutputs) in [
            (FlexRoutingMode.mono, 2, [0], [1]),
            (.stereo, 4, [0, 1], [2, 3]),
            (.perSound, 6, [4, 5], [2, 3])
        ] {
            let layout = FlexOutputLayout(mode: mode, channels: UInt32(channels))!
            let store = PerformanceStore()
            store.setlist = TestFixtures.setlist()
            for index in store.setlist.patches.indices {
                store.setlist.patches[index].layers[0].channelSettings.hardwareOutputPair = 2
            }
            try store.audio.prepareOffline(routing: layout)
            store.start()
            assert(store.audio.running && store.audio.activeOutputLayout == layout)
            store.master = 0.55
            for index in 1..<15 { store.setGain(index, 0) }
            store.reverb = 0
            store.tonicCrossover = 0.05
            store.setTonicInstrument(TestFixtures.padSound())
            store.toggleTonic(0)
            func energy(_ frames: Int = 25) throws -> [Double] {
                var sums = Array(repeating: 0.0, count: channels)
                for _ in 0..<frames {
                    let buffer = try store.audio.offlineBlock()
                    for channel in 0..<channels {
                        let samples = buffer.floatChannelData![channel]
                        for frame in 0..<Int(buffer.frameLength) {
                            assert(samples[frame].isFinite)
                            sums[channel] += Double(samples[frame] * samples[frame])
                        }
                    }
                }
                return sums
            }
            func check(_ sums: [Double], _ outputs: [Int], source: String) {
                for channel in sums.indices {
                    if outputs.contains(channel) { assert(sums[channel] > 0.00001, "\(mode) \(source): \(sums)") }
                    else { assert(sums[channel] < 0.00000001, "\(mode) \(source) leaked to output \(channel + 1): \(sums)") }
                }
            }
            _ = try energy()
            check(try energy(), padOutputs, source: "pad")
            store.panic()
            _ = try energy()
            store.noteOn(60)
            check(try energy(), keyOutputs, source: "keys")

            if mode == .perSound {
                store.panic()
                var edit = store.patch.layers[0]
                edit.channelSettings.hardwareOutputPair = nil
                store.commitLayer(0, edit)
                _ = try energy()
                assert(store.patch.layers[0].channelSettings.hardwareOutputPair == nil)
                store.noteOn(60)
                check(try energy(), [0, 1], source: "keys after reassigning and restarting the graph")
                store.choose(1)
                for index in 1..<15 { store.setGain(index, 0) }
                _ = try energy()
                store.noteOn(60)
                check(try energy(), [4, 5], source: "keys after patch recall")
            }
            print("Rendered routing mode \(mode)")
            store.stopAudio()
        }
        print("PASS native output routing: mono, separate stereo, per-sound reassignment and patch recall")
        #endif
    }
}
