import Foundation

/// Optional integration exercise. Generate original NSMP fixtures with the
/// selected local OpenNord checkout and pass their directory via the environment.
@main struct NordExternalSampleTests {
    @MainActor static func main() async throws {
        #if os(macOS)
        guard let root = ProcessInfo.processInfo.environment["WORSHIP_KEYS_GENERATED_NORD_FIXTURES"],
              LocalNordProgramDecoder.executable != nil else {
            print("SKIP local OpenNord sample decoder and generated fixtures are not configured")
            return
        }
        let store = PerformanceStore()
        store.setlist = TestFixtures.setlist()
        try store.audio.prepareOffline()
        store.start()
        defer { store.stopAudio() }
        for index in 1..<15 { store.setGain(index, 0) }
        store.reverb = 0
        for (index, name) in ["Generated-2.nsmp", "Generated-3.nsmp3", "Generated-4.nsmp4"].enumerated() {
            let file = URL(fileURLWithPath: root).appendingPathComponent(name)
            let recognized = store.importNordFile(file)
            assert(recognized)
            let deadline = Date().addingTimeInterval(30)
            while store.libraryImportBusy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            assert(!store.libraryImportBusy && store.librarySounds.count == index + 1, store.libraryImportProgress ?? "No import result")
            let entry = store.librarySounds[index]
            assert(entry.name == "Generated Worship Keys Pad")
            store.addLibrarySound(entry, index: 0)
            store.noteOn(60)
            var energy = 0.0
            for _ in 0..<20 {
                let block = try store.audio.offlineBlock()
                for frame in 0..<Int(block.frameLength) {
                    let value = block.floatChannelData![0][frame]
                    assert(value.isFinite)
                    energy += Double(value * value)
                }
            }
            assert(energy > 0.00001, "\(name) did not render")
            store.panic()
        }
        print("PASS local OpenNord sample import: three generated codecs commit native sounds and render")
        #endif
    }
}
