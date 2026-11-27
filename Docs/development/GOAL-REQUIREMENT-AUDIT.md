# Original deconstruction requirement audit — 27 November 2026

This audit uses the original goal attachment and the owner's later amendments:
Nord, MainStage and Ableton are the active source families; macOS is first;
Solo/Mute strip buttons were removed. Existing sampler code is an internal
playback/conversion dependency. The goal remains active. A successful check below
supports its stated bounded behavior, not every variant of a vendor format.

The audit found a reproducible defect in learned effect controls after strip
reordering. REORDERED-MIDI-CONTROLS.md records the failure and correction. This
record distinguishes supported implementations from archived/unresolved behavior;
unsupported metadata retention is not counted as executable translation.

| Original requirement | Current authoritative implementation/evidence | What the evidence does not establish |
| --- | --- | --- |
| Common performance/source/definition/zone/effect concepts, stable IDs | `PerformanceDeconstruction` in MainStagePatch; Layer/Patch in Models; ExternalSound/NativeSamplerProgram/StageKeysSampler; PerformanceDeconstructionTests and MainStageLayerAssemblyTests | A universal executable representation of every proprietary engine or routing graph |
| Metadata, definitions, samples, internal velocity groups | Format tests assert reusable definitions and internal zones; source archives retain original bytes | Proprietary assets are not generated or distributed |
| MIDI, source parameters and unsupported components | Classified component/source records, retained envelopes and source archives; typed Nord section→organ-chain→rotary inputs; format reports/tests | All raw mappings are not automatically executable MIDI translations |
| Nord fork inspection/reuse with license boundary | NORD-DECODER.md; external Tools/decode-nord-program.py; fresh generated-only Tests/test-nord-decoder.py against clean fork 67386a5 | Other Nord models or permission to bundle AGPL decoder/source/assets with the MIT app |
| Nord piano/organ/synth sections and section identity | NordProgramTests; fresh real decoder yields seven instrument sections and one separate shared-organ context; current native adapter accepts it | This does not reconstruct proprietary Nord synthesis or sample libraries |
| Nord levels, saved activation, splits, sustain/octave controls | NordProgramTests includes actual lower/upper replacement audio at split boundary; unsupported/disjoint/crossfade topology refuses replacements | Other scenes, dynamic morphs, unverified hardware boundary conventions and source DSP |
| Nord effects/parameters and dependencies | NordEffectMappingTests; raw envelope and per-component reports; explicit opt-in independent correlations; unresolved engines remain silent | Correlated controls do not establish sonic equivalence |
| MainStage channels and concerts become independent strips | MainStageGuidedImportTests, MainStageConcertTests, MainStageLayerAssemblyTests | Unsupported synths, unavailable plugins and missing assets remain unresolved |
| MainStage splits/velocity/volume/pan/MIDI/effects, bus/master separation | MainStage source records and tests; partial source components retain scope; MainStageProcessing and EXS suites | Arbitrary bus graphs, macros, scripts and unsupported device parameters remain archived |
| Ableton chains/nested relationships and source identity | AbletonDeconstructionTests, AbletonSamplerControlTests, AbletonLiveSetTests | Unsupported/drum ownership and unresolved devices are not silently split into arbitrary playable sounds |
| Ableton alternatives and packages | AbletonPackWorkflowTests, AbletonPackAudioTests; explicit choice of preset/set and archive integrity | A package is not automatically layered into one performance |
| Ableton zones, levels, routing and unsupported devices/macros | Existing bounded adapters and tests; AbletonRoutingAdmissionTests refuses explicit unmatched/ambiguous outputs including cache reuse | Raw send units, arbitrary group summing, selectors/macros and source effects are not all executable translations |
| Multisample regions stay inside one instrument; samples reused | MainStageLayerAssemblyTests, AbletonDeconstructionTests, AbletonSamplerControlTests, NativeBankRestorationTests | Independent oscillator/sample zones are not arbitrarily treated as separate performance instruments |
| Instrument selection, gain/pan, key/velocity/transpose controls | Existing SoundEditor/keyboard layer editors and format/Store tests | Platform-specific physical device qualification is separate |
| Envelope/filter controls where supported | SamplerEnvelopeWorkflowTests/SamplerEnvelopeEditTests; native sampler editor and existing filter controls | Unsupported source-specific modulators/filter engines remain explicit |
| MIDI effect, three audio slots, EQ and compressor | Existing Layer/ChannelSettings models, editors, signal-order and effect tests; source component destinations bounded in validation | More recovered source effects than available slots are not silently flattened |
| Independent replacement/removal/reordering/combination | Store/format tests, AllSoundSlotsTests, strip editing; ReorderedMIDIControlsTests corrects learned effect targets and pending learn on both reorder paths | A current MIDI reorder fix does not qualify every possible graph failure/rollback during reorder |
| Reusable strip saving and reopening | MainStageGuidedImportTests, NordProgramTests, AbletonReviewImportTests and native strip workflow tests | Patch-level shared graph dependencies still need explicit reusable-preset handling; portable source archives remain refused |
| Separate local/strip/shared/master effect scopes | PerformanceDeconstructionTests and NordEffectMappingTests; source components retain their scope | An archived processor is not an active translated processor |
| Shared buses without duplicated inserts | SharedBusGraphTests, SharedBusBranchingTests, ReviewedSharedHallWorkflowTests; ReviewedNordSharedGraphTests verifies explicit source-proposal activation and native paths | Known Nord topology and selected native approximations are bounded; arbitrary vendor send units, unsupported processors and original sound equivalence remain unverified |
| Inspect saved source-to-destination mapping after edits | Saved report comparison and PerformanceDeconstructionTests; native Patch Settings walkthrough; unchanged saved session bytes | Configuration comparison is not runtime resource readiness |
| Explicit fifteen-position selection with retained metadata | MainStageLayerAssemblyTests, AbletonReviewImportTests; Plan.assemble checks selection/count and retains omitted source records | Bounded parser input limits still reject oversized source documents explicitly |
| Five-layer tonic remains independent | Existing tonic engine and TonicPadTests/StripSoloTests; imported assembly only fills fifteen sound positions | Physical rig latency and soak are separate release gates |
| Pre-import source overview and partial success | SoundImportView component/source reports; generated format and Store review tests; unresolved sources stay silent while healthy sources render | Basic MainStage/Ableton pre-import walkthroughs are recorded in IMPORT-REVIEW-UI-VALIDATION.json; every error/cancel/source variant remains unverified |
| Exact source preservation and honest missing assets | Retained-byte/hash tests across formats; partial selected/inherited concert tests; transactional/recovery suites | Retained bytes do not grant redistribution rights or make an archive playable |
| Original ten numbered test properties | Independent count/zones/splits/levels/scope/missing assets/round-trip/edit isolation/native playback assertions exist across named format tests; shared routing has dedicated native workflow coverage | Broader claims require broader fixtures; private-fixture skips are not passes |
| Local build, regression, review, local commit; no unapproved merge | Versioned validation records and local Git history; builds outside checkout; current work is local | No issue closure, public release, hosted CI or hardware qualification is implied |

## Remaining audit and implementation work

Native shared processing now supports separate stages and feed-forward links.
Explicit Nord review can activate selected native proposals using known decoded
relationships and acknowledged native unity bus levels. Original parameters and
unselected/unsupported components remain archived. This is not automatic general
source routing or sonic equivalence. Reusable strip presets still need shared
processing dependency handling; source-specific master scope and remaining source
variants need further implementation or explicit unsupported classification.

The end-to-end acceptance audit also still needs to reconcile every required
source variant and user flow with current runtime evidence, including the remaining
source variants and failure/cancel paths. Basic native MainStage/Ableton review
walkthroughs now have a separate evidence record. A table of existing test names is not
proof of complete acceptance. The current MIDI reorder correction is concrete audit
progress, not a declaration that the full goal is complete.

Nord relationship audit checkpoint: the decoder model distinguishes the shared
organ chain and downstream rotary, including explicitly enabled piano/synth To
Rotary participants. The consumer now retains these as typed source-input IDs and
shows their names as archived topology in import/saved reports. This improves the
original relationship representation; executable shared source processing remains
unresolved. See NORD-SOURCE-TOPOLOGY.md.

Shared effect-instance checkpoint: the Nord organ chain is now a routing/grouping
record plus six individually scoped processor records, with stable source order
and bounded native control proposals. The rotary has an explicit partial control
proposal and isolated native render check. Shared proposals remain inactive and
are excluded from strip insert selectors. Separate shared-stage ownership and
rollback/tail integration were required before source-graph execution. The next
checkpoint below supplies one internal stage, without claiming source activation.

Native shared-host checkpoint: `ExternalInstrumentRack` now owns one ordered
shared processing graph with independent post-fader input sends. The dedicated
SharedProcessingHostTests verifies actual offline playback, live controls,
rollback and bounded tails; see SHARED-PROCESSING-HOST.md. This internal API is
not wired to serialized Patch data, user review or source graph activation.
Multiple stage identities, bus-to-bus routes, persistence/recovery and the
source-specific parameter decisions remain implementation work.

Saved-chain checkpoint: schema 11 adds one explicitly authored native shared
chain to Patch. Stable layer-ID sends survive swaps, duplication and Store
restart with actual offline playback; Patch Settings has Confirm/Discard controls.
See SAVED-SHARED-PROCESSING.md and its validation record. This is manual native
processing, not automatic reconstruction of an imported source graph. Native
window access was unavailable for the interactive editor walkthrough in this
session, so build/Store evidence does not establish its visual usability.
Multiple stage identities, stage-to-stage/master routes, source-review bindings
and strip-preset shared dependencies remain required work.

Multi-bus checkpoint: schema 12 and SharedAudioGraph now preserve separate native
stages, independent main returns and feed-forward stage links. Generated native
tests verify both an upstream→downstream path and a direct input to the downstream
stage, plus persistent identity and rollback. See SHARED-BUS-GRAPH.md. This resolves
the internal one-stage limitation, not the remaining source-import translation
and whole-app master/preset dependencies. Archived vendor topology is not activated
automatically.

The multi-bus Mac build now has a bounded interactive evidence record: generated
data, native AX editing, visible screenshots, Confirm/Discard/dismissal, connection
admission, bus deletion and patch-lock controls, with matching saved JSON. This
supersedes the preceding session's window-access limitation for the new build; it
does not establish every accessibility, keyboard or device workflow.

Reviewed Nord graph checkpoint: report version 5/session schema 13 records selected
source component IDs, native stage IDs, source-input levels and original direct
routes separately from immutable source components. Assembly generates separate
organ and rotary stages, omits unselected instrument sends without losing their
provenance, and revalidates the current replacement library before retaining the
original source bytes. The generated native playback and provenance test passes;
see REVIEWED-NORD-SHARED-GRAPH.md for final validation scope and open work.
