# Import compatibility for the deconstruction work

## Implemented slice

Existing MainStage `.patch` inspection, retained CST/metadata hashes, supported
EXS conversion and installed-AU state hosting remain the actual adapters. The new
review/assembly path produces independent strips from converted instrument
channels, preserves channel settings already translated by those adapters, and
retains missing/unsupported instruments visibly. It does not translate additional
MainStage concert schemas, synthesizers, macros or bus topology. Buses explicitly
marked Channel_inputIsBus are not playable strips. Unidentified topology remains
unverified and is documented, not silently declared compatible.

Sample/velocity groups remain inside ExternalSound/NativeSamplerProgram. The
original source archive and component findings distinguish retained data from
playable conversion. Effect translations retain their existing approximation
notes; no vendor DSP equivalence is claimed. Shared bus effects are not duplicated
onto strips. Unsupported source metadata survives explicit omissions above the
fifteen-position limit. No tonic slot is consumed.

## Nord investigation

Local authorized fork: `/private/tmp/opennord-bundle-support`, remote
WorshipWarehouse/opennord, local revision `a4ee7d847fefcb93361f6dae56025e11da41adf6`.
Its ns4/types.ts describes per-source piano/organ/synth layers (up to two piano,
two organ, three synth), references rather than embedded audio, and shared organ
processing. fx-panel.ts exposes section/shared processor scope. These are
source-documented findings, not independent hardware/sonic verification.

The fork LICENSE is AGPL-3.0. No code/tables/assets were copied into this MIT app.
A compatible decoder-integration/licensing boundary and authorized sound inputs
remain unresolved; do not invent proprietary engines or call the whole Nord
family supported. MainStage provides the first independent playable slice while
that boundary is settled. Other requested importers remain separately tracked;
no new Ableton/SFZ/Decent Sampler support is claimed by LOCAL-001.

## Current concert slice (22 November 2026)

The earlier limitations above are historical. The bounded concert hierarchy and
explicit leaf selection now feed the existing channel converter; parent, bus and
master scope remain distinct. See MAINSTAGE-CONCERTS.md for current behavior,
verified generated playback and remaining alias/routing/engine limitations.
