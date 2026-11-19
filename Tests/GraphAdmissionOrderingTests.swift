import Foundation
import AVFoundation

/// A rejected candidate must never be restarted, even briefly, before rollback.
@main struct GraphAdmissionOrderingTests {
    static func main() throws {
        let store = PerformanceStore()
        store.setlist = TestFixtures.setlist()
        try store.audio.prepareOffline(); store.start()
        defer { store.stopAudio() }
        store.audio.space(0)
        store.tonicSound = TestFixtures.padSound(); store.toggleTonic(0)
        store.metronome = true
        store.captureSnapshot(0); store.save()
        let rack = store.audio.externalRack!
        let oldLayer = store.patch.layers[0]
        weak var oldUnit = rack.unit(channel: 0)
        weak var otherUnit = rack.unit(channel: 1)
        let snapshot = store.activeSnapshot
        let tonic = store.tonicSound
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let document = try encoder.encode(store.setlist)
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STAGEKEYS_DATA_DIR"]!)
        let saved = try Data(contentsOf: root.appendingPathComponent("setlist.json"))
        let settings = try Data(contentsOf: root.appendingPathComponent("settings.json"))
        store.noteOn(60); store.setSustain(true); store.noteOff(60)
        store.noteOn(67)
        let nodes = rack.debugOwnedNodeCount
        let tails = rack.debugRetiredTailCount

        var replies: [(AVAudioUnit?, Error?) -> Void] = []
        rack.debugInstantiate = { _, reply in replies.append(reply) }
        let identity = ExternalAUIdentity(type: 0x61756d75, subtype: 0x6f726472,
                                          manufacturer: 0x54657374, name: "Generated ordered admission")
        var proposed = oldLayer
        proposed.external = ExternalSound(kind: .audioUnit, name: identity.name, component: identity)
        proposed.pluginState = try rack.stateData(channel: 0)
        proposed.gain = 0.15

        var candidateRestarts = 0
        var candidateRestorations = 0
        var rollbackRestarts = 0
        rack.debugGraphFault = { point in
            switch point {
            case .pluginStateApplied:
                return NSError(domain: "GeneratedAdmission", code: 913)
            case .restartEngine:
                if rack.unit(channel: 0) === oldUnit { rollbackRestarts += 1 }
                else { candidateRestarts += 1 }
            case .restoreSamplers:
                if rack.unit(channel: 0) !== oldUnit { candidateRestorations += 1 }
            default: break
            }
            return nil
        }
        // Repeated failures must not publish the proposed layer or accumulate graph nodes.
        for _ in 0..<3 {
            try ExternalInstrumentRack.allowBlockedLoads()
            let callbacks = rack.debugInstantiationCallbacks
            store.commitLayer(0, proposed)
            assert(replies.count == 1 && store.patch.layers[0] == oldLayer)
            replies.removeFirst()(AVAudioUnitSampler(), nil)
            let deadline = Date().addingTimeInterval(3)
            while rack.debugInstantiationCallbacks == callbacks && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            assert(rack.debugInstantiationCallbacks == callbacks + 1)
            assert(candidateRestarts == 0, "A rejected candidate was restarted before rollback")
            assert(candidateRestorations == 0, "A rejected candidate was reloaded before rollback")
            assert(store.started && store.audio.running)
            assert(rack.unit(channel: 0) === oldUnit && rack.unit(channel: 1) === otherUnit)
            assert(rack.debugOwnedNodeCount == nodes && rack.debugRetiredTailCount == tails)
            assert(store.patch.layers[0] == oldLayer && store.activeSnapshot == snapshot)
            assert(store.tonicSound == tonic && store.tonic == 0 && store.metronome)
            assert(store.held.contains(67) && store.sustain)
            assert(rack.debugNoteIntentCount(0) == 2)
            assert(try! encoder.encode(store.setlist) == document)
            assert(try! Data(contentsOf: root.appendingPathComponent("setlist.json")) == saved)
            assert(try! Data(contentsOf: root.appendingPathComponent("settings.json")) == settings)
            assert(rack.lastGraphFailure?.operation?.code == 913)
            assert(rack.lastGraphFailure?.rollbackSucceeded == true)
        }
        assert(rollbackRestarts == 3, "Each rejection should restart only the retained graph")

        // Cancellation can arrive during a plugin's state setter. Recheck the
        // request generation after preparation, not only before invoking it.
        try ExternalInstrumentRack.allowBlockedLoads()
        rack.debugGraphFault = { point in
            if case .pluginStateApplied = point { rack.cancelPendingLoad(0) }
            if case .restartEngine = point, rack.unit(channel: 0) !== oldUnit { candidateRestarts += 1 }
            return nil
        }
        let cancelledCallbacks = rack.debugInstantiationCallbacks
        store.commitLayer(0, proposed)
        assert(replies.count == 1)
        replies.removeFirst()(AVAudioUnitSampler(), nil)
        let cancelledDeadline = Date().addingTimeInterval(3)
        while rack.debugInstantiationCallbacks == cancelledCallbacks && Date() < cancelledDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        assert(rack.debugInstantiationCallbacks == cancelledCallbacks + 1)
        assert(rack.unit(channel: 0) === oldUnit, "A state-time-cancelled candidate was installed")
        assert(candidateRestarts == 0)
        assert(store.patch.layers[0] == oldLayer && store.started && store.audio.running)
        assert((try! ExternalInstrumentRack.blockedComponentIDs()).isEmpty)
        assert(try! encoder.encode(store.setlist) == document)
        assert(try! Data(contentsOf: root.appendingPathComponent("setlist.json")) == saved)
        assert(store.held.contains(67) && store.sustain)

        // The document owner may also revoke admission during state restore
        // without changing the rack token (for example a newer layer revision).
        var mayInstall = true
        var documentRejected: Bool?
        rack.debugGraphFault = { point in
            if case .pluginStateApplied = point { mayInstall = false }
            return nil
        }
        assert(store.audio.configure(0, proposed, shouldInstall: { mayInstall }, completion: { documentRejected = $0 }))
        assert(replies.count == 1)
        replies.removeFirst()(AVAudioUnitSampler(), nil)
        let documentDeadline = Date().addingTimeInterval(3)
        while documentRejected == nil && Date() < documentDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        assert(documentRejected == false && rack.unit(channel: 0) === oldUnit,
               "A candidate was admitted after its document predicate changed during state restore")
        assert(store.started && store.audio.running && store.held.contains(67) && store.sustain)
        assert(try! encoder.encode(store.setlist) == document)

        // Observe the retained instrument without tonic/click or other-layer audio hiding silence.
        store.audio.metronome(false, settings: store.metronomeSettings)
        for channel in 1..<16 { store.audio.gain(channel, 0, seconds: 0) }
        var energy = 0.0
        for _ in 0..<24 {
            let block = try store.audio.offlineBlock()
            for frame in 0..<Int(block.frameLength) {
                let value = block.floatChannelData![0][frame]
                assert(value.isFinite); energy += Double(value * value)
            }
        }
        assert(energy > 0.01, "Retained instrument must still render its owned notes")
        // Cancellation is not permission to hide a failed rollback restart.
        // A retained working graph may be reported only if it actually resumed.
        try ExternalInstrumentRack.allowBlockedLoads()
        rack.debugGraphFault = { point in
            if case .restartEngine = point { return NSError(domain: "com.apple.coreaudio.avfaudio", code: 914) }
            return nil
        }
        var cancelled: Bool?
        let callbacks = rack.debugInstantiationCallbacks
        assert(store.audio.configure(0, proposed, shouldInstall: { false }, completion: { cancelled = $0 }))
        assert(replies.count == 1)
        replies.removeFirst()(AVAudioUnitSampler(), nil)
        let deadline = Date().addingTimeInterval(3)
        while cancelled == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        assert(rack.debugInstantiationCallbacks == callbacks + 1 && cancelled == false)
        assert(!store.audio.running)
        assert(!store.started && store.audioFailed, "Cancellation hid a rollback failure and left the UI reporting Running")
        assert(store.audioStartup.failure?.kind == .graphRecoveryRequired)
        assert(store.held.isEmpty && !store.sustain)
        assert(rack.lastGraphFailure?.rollbackSucceeded == false && rack.lastGraphFailure?.restart?.code == 914)
        assert(try! encoder.encode(store.setlist) == document)
        assert(try! Data(contentsOf: root.appendingPathComponent("setlist.json")) == saved)
        rack.debugGraphFault = nil
        store.start()
        assert(store.started && store.audio.running)
        store.audio.metronome(false, settings: store.metronomeSettings)
        store.audio.space(0)
        for channel in 1..<16 { store.audio.gain(channel, 0, seconds: 0) }
        store.noteOn(64)
        var recoveredEnergy = 0.0
        for _ in 0..<24 {
            let block = try store.audio.offlineBlock()
            for frame in 0..<Int(block.frameLength) {
                let value = block.floatChannelData![0][frame]
                assert(value.isFinite); recoveredEnergy += Double(value * value)
            }
        }
        assert(recoveredEnergy > 0.01, "Manual retry must render the retained document after cancelled rollback failed")
        // Retired sounds may lose their source storage without invalidating a
        // rollback of the currently resident/active instruments.
        let obsolete = TestFixtures.sound(3)
        let replacement = TestFixtures.sound(4)
        var loaded = false
        rack.load(obsolete, channel: 2) { if case .success = $0 { loaded = true } }
        assert(loaded)
        loaded = false
        rack.load(replacement, channel: 2) { if case .success = $0 { loaded = true } }
        assert(loaded && rack.debugRetiredTailCount >= 2)
        try FileManager.default.removeItem(at: rack.libraryURL.appendingPathComponent(obsolete.fileName!))
        let activeSamplers = (0..<16).compactMap { rack.unit(channel: $0) as? AVAudioUnitSampler }.count
        let restorations = rack.samplerRestorationCount
        enum RejectedEdit: Error { case expected }
        do {
            try store.audio.withGraphChanges {
                try rack.remove(2)
                throw RejectedEdit.expected
            }
            assertionFailure("Expected rejected graph edit")
        } catch RejectedEdit.expected { }
        assert(store.started && store.audio.running, "An unavailable retired sample poisoned rollback of active voices")
        assert(rack.samplerRestorationCount - restorations == activeSamplers,
               "Rollback must reload active original samplers, never retired sample files")
        assert(try! encoder.encode(store.setlist) == document)
        // A newer user fader edit during state preparation belongs to the
        // retained document, and must be audible after the candidate is rejected.
        func instrumentEnergy() throws -> Double {
            store.audio.metronome(false, settings: store.metronomeSettings)
            store.audio.space(0)
            for channel in 1..<16 { store.audio.gain(channel, 0, seconds: 0) }
            var total = 0.0
            for _ in 0..<24 {
                let block = try store.audio.offlineBlock()
                for frame in 0..<Int(block.frameLength) {
                    let value = block.floatChannelData![0][frame]
                    assert(value.isFinite); total += Double(value * value)
                }
            }
            return total
        }
        let beforeFader = try instrumentEnergy()
        assert(beforeFader > 0.01)
        weak var retained = rack.unit(channel: 0)
        rack.debugGraphFault = { point in
            if case .pluginStateApplied = point { store.setGain(0, 0.17) }
            return nil
        }
        let editedCallbacks = rack.debugInstantiationCallbacks
        store.commitLayer(0, proposed)
        assert(replies.count == 1)
        replies.removeFirst()(AVAudioUnitSampler(), nil)
        let editedDeadline = Date().addingTimeInterval(3)
        while rack.debugInstantiationCallbacks == editedCallbacks && Date() < editedDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        assert(rack.debugInstantiationCallbacks == editedCallbacks + 1)
        assert(rack.unit(channel: 0) === retained && store.patch.layers[0].external == oldLayer.external)
        assert(store.patch.layers[0].gain == 0.17 && store.started && store.audio.running)
        rack.debugGraphFault = nil
        let afterFader = try instrumentEnergy()
        assert(afterFader < beforeFader * 0.15 && afterFader > beforeFader * 0.01,
               "Rollback discarded the audible value of a newer document fader edit")
        store.save()
        let persisted = try JSONDecoder().decode(Setlist.self, from: Data(contentsOf: root.appendingPathComponent("setlist.json")))
        assert(try! encoder.encode(store.setlist) == encoder.encode(persisted))
        print("PASS: admission/cancellation ordering, retained playback/documents, recovery, inactive tails and latest fader intent")
    }
}
