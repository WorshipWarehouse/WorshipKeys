# macOS qualification matrix and runnable harness

Refs #37. Current policy: macOS first; physical iPad qualification is deferred.
**No Mac rig is hardware-qualified by this document.** Deployment/build support
is different from tested latency, resource and live-use support.

| Candidate | OS / architecture | Interface / controller | Target rate / buffer | Current evidence | Qualification |
| --- | --- | --- | --- | --- | --- |
| Local Mac `Mac16,10`, 16 GiB | macOS 27.2, arm64 | AudioBox USB 96; MIDI source reports Alesis Prestige | 48 kHz, 128/256 | Read-only inventory and generated offline probes | Unqualified: no calibrated capture or live soak |
| Apple Silicon Mac, other model | macOS 13+ deployment target | Each named wired interface/controller separately | 48 kHz, 128/256 | Not run | Unqualified |
| Intel Mac | macOS 13+ deployment target | Each named wired interface/controller separately | 48 kHz, 128/256 | Universal build is not runtime evidence | Unqualified |

Older/newer OS versions, Bluetooth/wireless routes, other sample rates and other
interfaces are not inferred from these rows. The offline graph's C engines use
48 kHz; the harness deliberately does not relabel a resampled path as a native
44.1/96 kHz measurement. Five independent tonic sources are future app work;
this baseline can exercise only the existing single tonic slot.

## Build and run the actual graph

```sh
python3 Tests/test-mac-qualification.py
python3 Tools/qualify-mac.py inventory /private/tmp/uwk-rig-build
python3 Tools/qualify-mac.py run /private/tmp/uwk-rig-128 --reuse-build /private/tmp/uwk-rig-build --seconds 60 --frames 128
python3 Tools/qualify-mac.py run /private/tmp/uwk-rig-256 --reuse-build /private/tmp/uwk-rig-build --seconds 60 --frames 256
```

Every destination must be fresh and outside the checkout. Compilation uses the
existing library-runner source plan, Swift `-O`, C `-O2` and DEBUG diagnostic
instrumentation. It hashes the consumed sources/headers, compiler commands,
executable and shared core, and records revision/dirty state, OS, machine, RAM,
Python, Swift and Xcode. Build reuse requires the same revision, source hashes
and compiled hashes; it refuses stale or modified artifacts.

The diagnostic client uses `AudioController`/`ExternalInstrumentRack` and their
actual native sampler, EQ/compressor, three effect slots and master path. Original
integer-cycle sample/preset fixtures are generated only in isolated output data.
The default workload is 15 sound slots, four held source keys per slot through a
chord arpeggiator, three enabled audio effects plus dedicated EQ/compression, and
one legacy tonic source. Configuration and fixture hash accompany each result.
No user samples/setlists or hardware MIDI input are consumed, and hardware audio
is never started. Inventory enumerates names/channels/counts without selecting a
device, changing preferences or sending notes.

Defaults are predeclared diagnostic thresholds, not established product limits:
2 GiB process RSS, 256 MiB observed RSS growth, 100% average process CPU (one-core
units), p99 offline render cost below 80% of nominal block duration, adjacent
sample difference below 0.2, settled release RMS below 0.00001, signal RMS above
0.00001 and no control-clock gap above two seconds. All overrides are recorded.
Do not raise a failed threshold after seeing the result to claim qualification.

## Evidence and interpretation

`configuration.json` declares the load and budgets before execution.
`provenance.json` and `build-commands.json` identify code/toolchain.
`context.json` records before/after load averages; other applications are not
controlled or silently stopped. `journal.jsonl` checkpoints wall/sample time,
CPU/RSS, ownership and recovery. `result.json` records signal/invalid/overload,
release, bounded render-cost histogram percentiles and resource results. Process
identity/phase is recorded locally. Interrupted/timed-out/failed processes cannot
be reported as successful completed runs.

Resource checks run on the control side once per second and stop a run whose
observed budget is exceeded. Continuous elapsed time includes sleep; gross gaps
abort rather than counting a sleeping machine as a completed soak. A wall-paced
run waits for sample time; `--fast` is explicitly a sample-duration regression,
not a wall-duration soak. The render-cost measurement includes manual-render
client/buffer cost. It is not the realtime callback's execution time.

Checkpoint RSS peak is sampled; process lifetime peak RSS is separately reported.
Neither is phys_footprint or allocation attribution. CPU is process CPU time,
not an Instruments attribution or the CPU of arbitrary remote AU host processes.
Source-key and node counters are bounded ownership checks, not proof of no leaks.
The discontinuity threshold is a heuristic, not an audible-click detector.
Hardware underruns, audible clicks and wired latency remain null/unmeasured.
Missing, non-finite and overload results must never be converted to an unmeasured
zero or discarded from a favorable average.

A 30-second exploratory 15-layer / four-key / tonic / effects probe at 128 frames
missed its declared p99 budget (2.69 ms upper bin versus 2.13 ms budget). A repeat
also missed it. Concurrent build activity was not controlled; retain these as
exploratory loaded-system evidence, not proof of a supported/unsupported physical
rig. They had zero invalid/overload samples and zero remaining note intent, which
does not turn the missed cost budget into a pass. Matched sequential observations
must retain both failures and successes with their context.

## Long runs and profiler attribution

For eight hours of **offline** wall-paced graph evidence (not physical qualification):

```sh
python3 Tools/qualify-mac.py run /private/tmp/uwk-offline-eight-hours --seconds 28800 --frames 256
```

Do not treat 28,800 sample seconds in `--fast` mode as eight hours. Preserve any
partial journal if interrupted. A failed short profile needs investigation before
claiming a long profile as supported. CLI SIGTERM/interrupt/timeout terminates its
owned child process group and records failure; do not use a timer automation to
mark an unfinished run complete.

For CPU attribution or allocation/lifetime questions, use Instruments on this
isolated generated-content process. `xcrun xctrace help record` documents
`--template`, `--time-limit`, `--output`, `--env` and `--launch --`. Use Time Profiler
for CPU and Allocations for allocations, save the exact command/template/version
and trace outside the checkout, and preserve the matching code/configuration.
Trace only the diagnostic process, not all processes. Instrumented timings are a
separate run and cannot replace uninstrumented cost measurements.

Physical capture and live soak steps are in [the AudioBox/Alesis procedure](AUDIOBOX-ALESIS-CAPTURE.md).
No signed/notarized/distributed build or release readiness is established here.

## Sequential local observations — 19 November 2026

The same frozen optimized diagnostic build was run sequentially for 30 sample
seconds at each buffer size, wall-paced, with 15 layers / four held keys, effects,
one tonic source and recovery every ten seconds. No build/test/profiler was
launched concurrently by this task. Other application/background activity was
not controlled. These are short observations, not a soak or hardware comparison.
The generated arpeggiator is advanced at block boundaries; different block sizes
therefore do not produce sample-identical MIDI or audio.

| Frames | p99 upper bound / declared budget | Worst render | Average process CPU | Observed RSS growth | Result |
| --- | --- | --- | --- | --- | --- |
| 128 | 2.63 / 2.13 ms | 20.33 ms | 51.21% | 151,076,864 bytes | Failed p99 budget |
| 256 | 4.25 / 4.27 ms | 23.06 ms | 40.02% | 126,992,384 bytes | Passed declared offline checks |

Both recorded two injected recoveries, zero non-finite/overload samples, zero
remaining note owners and settled release RMS zero. There were 100 and 17 blocks
respectively above nominal duration; these are offline costs, not measured
hardware underruns. The 256-frame p99 margin is small and does not establish
reliable live headroom. No thresholds were changed between these observations.

[Machine-readable observations](MAC-QUALIFICATION-OBSERVATIONS.json) retain exact
configuration, source/toolchain/binary hashes, raw-record hashes, before/after
load averages and results. Local raw artifacts are in
`/private/tmp/ukeys-f14-evidence/matched-native-{128,256}`; they are temporary local
evidence, not durable hosted artifacts. A sandboxed attempt failed during Apple
sampler construction (`comp != nullptr`, native return -6); it produced a failure
record and was not counted as a render. Native runs required macOS Audio Component
access outside that sandbox. Hardware audio remained stopped.

Validation: the focused native library run passed AudioStartupTests,
AudioStartupRecoveryTests and SamplerStreamingStressTests (3 passed, no skips or
failures). The synthetic analyzer/safety suite passed 11 tests; the distribution
negative-fixture check passed. Unsigned universal macOS and simulator Release
artifact gates passed. Physical iPad remains deferred. Hosted Actions are blocked
by the account payment/spending restriction; local checks do not replace them.
The observation manifest records the dirty source bytes used at measurement;
subsequent documentation and an analyzer EOF whitespace cleanup do not revise
those historical hashes. No Instruments attribution was performed in those uninstrumented runs.
Follow-up own-process CPU attribution is recorded separately in
[MAC-CPU-PROFILE.md](MAC-CPU-PROFILE.md); it does not replace their timing evidence.
