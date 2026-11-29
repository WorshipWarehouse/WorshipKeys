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
        let profile = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let sibling = profile.appendingPathComponent("Generated_Worship_Keys_Pad.nsmp4")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: root).appendingPathComponent("Generated-4.nsmp4"), to: sibling)
        let original = Data("CBIN".utf8) + Data(repeating: 0, count: 54)
        let name = "Generated Worship Keys Pad"
        let preset: [String: Any] = [
            "schema": NordProgram.schema, "model": "ns4",
            "decoder": ["repository": "WorshipWarehouse/opennord", "revision": String(repeating: "a", count: 40), "license": "AGPL-3.0-or-later"],
            "source": ["bytes": original.base64EncodedString(), "sha256": AssetDigest.sha256(original), "fileName": "Generated.ns4y"],
            "program": ["parsed": true, "kind": "preset", "name": "Generated Synth Preset",
                "layers": [["kind": "synth", "id": "A", "enabled": true, "kbZones": "1111", "source": "samples",
                    "sample": ["id": 123, "name": name], "volume": ["value": "0.0 dB"]]]],
            "factoryDependencies": [["name": name, "filename": sibling.lastPathComponent]],
            "parameters": []
        ]
        let report = profile.appendingPathComponent("Generated Synth.uwknord")
        try JSONSerialization.data(withJSONObject: preset).write(to: report)
        let priorPatch = store.patch.id
        let count = store.setlist.patches.count
        store.importSelectedSources([report], as: .nord)
        for _ in 0..<2000 where store.isImportingSources { try await Task.sleep(nanoseconds: 10_000_000) }
        assert(!store.isImportingSources && store.setlist.patches.count == count + 1, store.libraryImportProgress ?? "No Nord result")
        assert(store.setlist.patches.last?.layers.first?.external == store.librarySounds.last?.sound)
        assert(store.librarySounds.count == 3 && store.patch.id == priorPatch)
        print("PASS local OpenNord sample import: three generated codecs commit native sounds and render")
        #endif
    }
}
