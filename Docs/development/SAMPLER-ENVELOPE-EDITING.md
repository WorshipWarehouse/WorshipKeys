# Imported sampler envelope editing

Sound Settings exposes an optional amplitude-envelope edit for converted native
sampler instruments with a representable amplitude route. High-velocity attack,
low-velocity attack, decay, sustain and release belong to the strip's
ChannelSettings, rather than its shared instrument definition or source preset.
Disabling the edit returns to the authored envelope. Attack Smoothing remains a
separate minimum applied afterward.

Existing conventional envelope banks retain their relative time/level differences.
An edit that would push any bank outside its supported range is refused before
releasing held notes or changing the audition draft. Ambiguous amplitude routing,
unsupported attack-factor modulation and unavailable source metadata do not
produce editable controls. This is a bounded native sampler edit, not arbitrary
AU parameter editing or a claim of source-engine equivalence.

## Persistence and runtime ownership

The optional override decodes as nil in existing documents. Session schema 7
protects the new playback semantics from silent loss in older builds; versions
1 through 6 remain readable and upgrade through the existing validated path.
The source files and external instrument identity remain unchanged. Reusable
instrument presets preserve the strip settings through the existing library
writer. The saved envelope is inactive while a strip uses a different kind of
instrument or external MIDI.

Preflight validates the derived document before committing. A successful native
load alone updates the envelope cache. Native graph restoration retains the
prepared document; parallel sample-branch rebuilds apply the same override.
A new envelope reloads the sampler and deliberately releases notes owned by the
strip. Built-in envelope edits retain their existing held-note behavior.

## Evidence

SamplerEnvelopeWorkflowTests uses generated Ableton metadata and generated audio
through PerformanceStore and the actual native audio engine. It verifies audible
preview, Confirm, Discard and reset; independently controlled instances of one
shared source; stale audition tokens; save/reopen and reusable instrument settings;
parallel branch rebuilds; sampler graph restoration; injected graph-failure
rollback; and unchanged preset/sample bytes. SamplerEnvelopeEditTests separately
checks bank offsets, velocity-attack routes, unrelated pitch envelopes and zones,
range refusal and native attack/release renders. SessionSchemaVersionTests covers
the version boundary and refusal of future payloads before interpreting them.

Final suite/build and interactive results are recorded in
SAMPLER-ENVELOPE-VALIDATION.json when available. Hardware latency, physical iPad
use, source-engine equivalence and prolonged live-rig qualification are separate
gates.
