# Native shared-processing host — 27 November 2026

This is an internal audio backend, not a completed import or saved-routing feature.
Archived Nord/MainStage/Ableton bus proposals do not activate it. The goal remains
active: persistent stage identities, source-to-stage bindings, review controls,
activation/recovery and reusable preset dependencies still need integration.

`ExternalInstrumentRack.configureSharedProcessing` hosts one ordered
`ImportedAudioGraph`, independent of instrument voices. At most twelve native
processor units are accepted, including nested audio-only racks. Instrument
branches, macros and MainStage controller/velocity semantics are rejected rather
than ignored. Each of the fifteen sound positions can send post-fader audio to
the one stage; tonic channel 15 cannot join implicitly. The stage return has its
own level. Removing a stage closes the return instead of exposing a dry bypass.

Structural changes use the existing main-thread graph transaction, sampler
restoration and rollback paths. Voice ownership includes its send mixer but not
the shared processors. Replacement retires the old graph once, with its return
level and bounded tail ownership. Rollback protects the previously active graph
from tail-cap eviction. Parameter-only edits retain the graph identity. Global
Panic resets the active stage and silences retired tails.

## Regression correction

The initial WIP test failed because a fixed energy threshold exceeded the expected
output after -12 dB processing and a 0.5 return. Its disabled send measured exactly
zero; the other input measured 0.000718 energy. The corrected independence check
compares against that input's own earlier baseline and the analytic attenuation.
The late-voice setup also inherited the empty position's cached zero fader; the
test now sets its live fader explicitly. It uses the same synthetic source/level
as the existing second voice. A rotary/reverb chain has evolving state, so its
late-voice check requires finite audible output and one common processor graph,
rather than claiming sample-identical output. Replacement rejection compares
actual playback before/after the fault with the same accepted chain.

The focused reused-core run passed every SharedProcessingHostTests assertion at
`/private/tmp/uwk-shared-stage-passed-20261127.log`. A fresh-core adjacent regression
run is recorded separately in SHARED-PROCESSING-HOST-VALIDATION.json. Initial failed
runs remain in /private/tmp; they are not counted as passing validation.

All fixtures are generated original PCM. These are offline native-engine checks,
not hardware latency, physical iPad, live-rig soak or source sonic-parity evidence.

Final local checks: the fresh focused run passed 5/5 checks. The complete suite
finished with 165 passed and 12 private-fixture skips, after the same keyboard
executable passed in isolation following its initial CoreMIDI-client assertion.
The original failed results, retry log, executable hash and unchanged-input
hashes remain recorded. The universal macOS Release artifact gate passed.
