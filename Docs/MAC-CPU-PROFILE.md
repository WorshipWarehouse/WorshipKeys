# Offline CPU attribution — 19 November 2026

Refs #37 / PR #51. The 128-frame diagnostic workload missed its predeclared p99
budget. Two Instruments Time Profiler captures investigate whether the workload's
CPU samples mostly belong to rendering or client/control work. No DSP behavior or
threshold was changed, and no performance improvement is claimed.

## Conditions and reproduction

Both captures use the exact optimized diagnostic executable/core already recorded
in MAC-QUALIFICATION-OBSERVATIONS.json (Swift -O, C -O2, diagnostic DEBUG), on the
same local Mac. Each runs 15 sample seconds, 48 kHz / 128 frames, 15 generated
sampler slots, four held source keys per chord arpeggiator, three enabled effects
and dedicated EQ/compression per slot, one legacy tonic source, wall-paced.
Injected recoveries are disabled to study steady rendering; this differs from
the earlier 30-second recovery probes. No other build/test/profiler was launched
concurrently by this task; background applications were not controlled.

Instruments / xctrace version: 27.2 (27B52), Time Profiler template, own launched
process only, 25-second recording limit. Both targets exited normally with code 1
because their completed result failed its cost budget. xctrace returned 54, saved
the trace, and its table of contents explicitly records target `exit(1)` and
“Target app exited”; neither capture was silently treated as a passing run.

Exact commands, configurations, source/binary hashes, target results, extraction
script and raw artifact hashes are in [the evidence record](MAC-CPU-PROFILE.json).
Local raw trace bundles/XML are under
`/private/tmp/ukeys-f14-evidence/time-profiler-128{,-repeat}` and are temporary,
not durable hosted artifacts. They remain outside Git because profiler metadata
can include machine identifiers. Only aggregates and hashes are checked in.

For a fresh capture use a new isolated output/data directory, the frozen
executable and configuration recorded there:

```sh
xcrun xctrace record --template 'Time Profiler' --output /absolute/path/output/cpu.trace --time-limit 25s --env STAGEKEYS_DATA_DIR=/absolute/path/output/data --target-stdout /absolute/path/output/target.log --launch -- /absolute/path/build/MacQualification run /absolute/path/output/configuration.json /absolute/path/output
xcrun xctrace export --input /absolute/path/output/cpu.trace --toc --output /absolute/path/output/toc.xml
xcrun xctrace export --input /absolute/path/output/cpu.trace --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' --output /absolute/path/output/samples.xml
```

## Observation

No warmup was excluded during capture. Analysis selects trace-relative seconds
[5, 15), after initialization, and only the launched MacQualification process.
The extraction resolves XML `id`/`ref` values; it sums sample weights by top leaf
symbol/binary and counts each inclusive symbol at most once per sample. These are
statistical sampled weights, not measured function durations. Inclusive weights
overlap and must not be added together. Unresolved addresses remain unresolved.

| Observation | First | Repeat |
| --- | --- | --- |
| Selected target CPU samples | 4,787 | 5,476 |
| Inclusive offlineBlock stack weight | 97.14% | 96.95% |
| Leaf effectProcess | 25.17% | 26.92% |
| Leaf sk_process_effects_stereo | 9.23% | 9.75% |
| Leaf sk_render | 9.36% | 9.70% |
| Leaf application core binary | 47.34% | 49.43% |
| Leaf CoreAudio binary | 33.03% | 31.48% |
| Instrumented p99 upper bound | 2.47 ms | 2.79 ms |

Both completed all 5,625 blocks, failed the unchanged 2.13 ms p99 budget, and
reported zero non-finite/overload samples and remaining note owners. Timings are
instrumented observations and do not replace the uninstrumented baseline.

The repeat supports prioritizing application effect/synth render work for further
investigation. It does not identify the cause of individual worst-case stalls.
CoreAudio contains unresolved frames, so its share cannot be labeled entirely as
sampler DSP. No allocation attribution, realtime callback deadline, hardware
underrun, audible-click, calibrated latency or eight-hour live-soak result follows
from this profile. Graph/DSP changes must respect their owning issue prerequisites
and receive independent correctness and matched performance verification.
