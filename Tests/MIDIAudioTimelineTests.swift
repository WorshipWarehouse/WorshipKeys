import Foundation

@main struct MIDIAudioTimelineTests {
    static func main() {
        sampleStampedSequenceOrdering()
        // A quarter second is an exact frame count at each engine rate.
        let anchorTime = 12.5
        for (rate, expected) in [(44_100.0, Int64(11_025)), (48_000.0, 12_000), (96_000.0, 24_000)] {
            let clock = MIDIAudioTimeline(sampleRate: rate, anchorSample: 480_000, anchorTime: anchorTime)
            assert(clock.sampleTime(for: anchorTime + 0.25) == 480_000 + expected)
            assert(clock.offsetFrames(for: anchorTime + 0.25) == expected)
            assert(clock.offsetFrames(for: anchorTime) == 0)
            assert(clock.offsetFrames(for: anchorTime + 0.5) == expected * 2)
        }

        let clock = MIDIAudioTimeline(sampleRate: 48_000, anchorSample: 1_000_000, anchorTime: 5)
        assert(clock.offsetFrames(for: 5.001) == 48, "1 ms at 48 kHz is 48 frames")
        assert(clock.offsetFrames(for: 5.0000104) == 0, "Half a frame rounds to the anchor")
        assert(clock.offsetFrames(for: 4.5) == -24_000, "Deadlines before the anchor are negative")
        assert(clock.isDeliverable(1_000_100, currentSample: 1_000_000))
        assert(!clock.isDeliverable(1_000_000, currentSample: 1_000_000))
        assert(!clock.isDeliverable(999_999, currentSample: 1_000_000))

        // Invalid or extreme input must not trap or fabricate a deadline.
        assert(clock.sampleTime(for: .infinity) == 1_000_000)
        assert(clock.sampleTime(for: .nan) == 1_000_000)
        assert(clock.sampleTime(for: 1e18) > 1_000_000)
        assert(clock.sampleTime(for: -1e18) < 1_000_000)
        let invalidRate = MIDIAudioTimeline(sampleRate: 0, anchorSample: 10, anchorTime: 2)
        assert(invalidRate.sampleTime(for: 3) == 10)

        let upper = MIDIAudioTimeline(sampleRate: 48_000, anchorSample: .max, anchorTime: 0)
        assert(upper.sampleTime(for: 1) == Int64.max)
        assert(upper.offsetFrames(for: 1) == 48_000)
        let lower = MIDIAudioTimeline(sampleRate: 48_000, anchorSample: .min, anchorTime: 0)
        assert(lower.sampleTime(for: -1) == Int64.min)
        assert(lower.offsetFrames(for: -1) == -48_000)

        print("PASS: deadline to sample time at 44.1/48/96 kHz, rounding, past deadlines, invalid input and deliverability")
    }
    /// Compose the actual scheduler with sample-time mapping. Arithmetic-only
    /// timeline tests cannot establish note ordering at a tempo transition.
    static func sampleStampedSequenceOrdering() {
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            let timeline = MIDIAudioTimeline(sampleRate:rate,anchorSample:480_000,anchorTime:0)
            let scheduler = MIDIFXProcessor(automaticallySchedule:false)
            var events: [(on:Bool,key:Int,pitch:Int,sample:Int64)] = []
            var pitches: [Int:Int] = [:]
            scheduler.onNoteAt = { _,key,pitch,_,_,at in
                pitches[key] = pitch
                events.append((true,key,pitch,timeline.sampleTime(for:at)))
            }
            scheduler.onOffAt = { _,key,_,at in
                events.append((false,key,pitches[key]!,timeline.sampleTime(for:at)))
            }
            var program = MIDIProgram(kind:.sequencer)
            program.subdivision=0.5; program.gate=1
            program.steps=[.init(pitch:0),.init(pitch:4),.init(pitch:7),.init(pitch:12)]
            scheduler.configure(channel:0,program:program,tempo:120)
            scheduler.noteOn(channel:0,key:60,pitch:60,velocity:1,sourceID:101)
            scheduler.advance(to:0.25)
            scheduler.updateTempo(60)
            scheduler.advance(to:0.5)
            scheduler.advance(to:0.75)
            scheduler.advance(to:1.25)
            scheduler.advance(to:1.5)
            scheduler.noteOff(channel:0,key:60)
            let beforePanic=events.count
            scheduler.panic(); scheduler.advance(to:20)
            assert(events.count == beforePanic && scheduler.nextDeadline == nil)
            let ons=events.filter(\.on)
            assert(ons.map(\.pitch) == [60,64,67,72])
            let expected=[0.0,0.25,0.75,1.25].map { Int64(($0*rate).rounded())+480_000 }
            assert(ons.map(\.sample) == expected,
                   "Tempo changes must retain authored order at exact sample deadlines")
            assert(zip(events,events.dropFirst()).allSatisfy { $0.sample <= $1.sample })
            let firstBoundary=events.filter { $0.sample == expected[1] }
            assert(firstBoundary.count == 2 && !firstBoundary[0].on && firstBoundary[1].on,
                   "A full gate releases before the next note-on at the same sample")
            let released=Set(events.filter { !$0.on }.map(\.key))
            assert(Set(ons.map(\.key)) == released, "Every generated note must be released")
        }
    }

}
