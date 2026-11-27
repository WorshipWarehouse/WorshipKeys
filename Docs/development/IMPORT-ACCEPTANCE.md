# Import acceptance evidence

Active scope: Nord, MainStage and Ableton; macOS first. The owner removed
Solo/Mute strip buttons after the original request. Backend control regressions
remain relevant. This table identifies evidence, not a claim of complete parity.

| Requirement | Current automated evidence | Remaining scope |
| --- | --- | --- |
| Actual source sound names | ImportedSoundNameTests and format regressions | Missing/unverified or never-recorded source names are not guessed; see IMPORTED-SOUND-NAMES.md |
| Independent instruments become separate strips | MainStageGuidedImportTests, NordProgramTests, AbletonDeconstructionTests | MainStageConcertTests covers bounded concert alternatives; AbletonLiveSetTests covers bounded set sources; AbletonPackWorkflowTests covers explicit ALP alternatives and retained-parent integrity |
| Zones remain inside an instrument | MainStageLayerAssemblyTests, AbletonDeconstructionTests, AbletonSamplerControlTests | Unsupported source-specific mapping semantics remain explicit |
| Splits/layer assignments and levels | MainStageGuidedImportTests, NordProgramTests, AbletonDeconstructionTests | Nord partial/disjoint/crossfade topology remains unresolved |
| Independent edits and volume | Same format tests, MainStageConcertTests, StripSoloTests, ReorderedMIDIControlsTests | More source-specific parameter translations |
| Effect scope and source/destination mapping | PerformanceDeconstructionTests, NordEffectMappingTests, ReviewedSharedHallWorkflowTests | Nord/MainStage/Ableton allow one explicit native hall replacement; automatic source topology and master translation remain unsupported |
| Shared processing is not duplicated | Same component/Nord tests, AbletonDeconstructionTests, ReviewedSharedHallWorkflowTests | Reviewed hall inputs share one native destination; original processors remain archived |
| Missing sounds permit partial import | MainStageGuidedImportTests, MainStageConcertTests (missing selected/inherited CSTs), AbletonReviewImportTests, NordProgramTests | Real-source dependencies are local, never public fixtures |
| Save/reopen and reusable instruments | Format tests and reviewed Store tests | Portable report sharing is explicitly refused pending policy |
| One strip edit does not mutate another | Format tests, StripSoloTests | Source envelopes/filters/MIDI coverage is bounded by adapter |
| Actual audio, not only parsing | Generated format render tests and AbletonSamplerControlTests | Original proprietary engines/assets and DSP equivalence unverified |
| Fifteen-source explicit selection | MainStageLayerAssemblyTests, AbletonReviewImportTests | All omitted-source metadata remains retained |
| Independent tonic engine | StripSoloTests and existing TonicPadTests | Physical hardware qualification is separate |
| Original bytes and transactional writes | Format tests, AbletonReviewImportTests, AbletonPackWorkflowTests, TransactionalImportTests | Crash-orphan staging ownership journal not implemented |
| Per-strip shaping controls | SoundSettingsControls, Editors and generated strip/audio tests | Native sampler overrides have model/runtime/editor integration and actual-engine workflow coverage; unsupported envelope routes stay explicit |
| Runtime resource restoration | NativeBankRestorationTests, GraphCompletionFailureTests, SamplerBoundaryRegressionTests | No new bank-import UI or format expansion requested |

The latest naming validation in IMPORTED-SOUND-NAMES-VALIDATION.json records157
passed,12 private-fixture skips and0 failures across159 Swift and10 C entries,
with exact input hashes. One Core MIDI client-creation failure passed an isolated
same-executable retry; the remaining suite resumed against the unchanged core.
The initial failure remains in the evidence. The universal Mac artifact passes.
IMPORTED-SOUND-NAMES-UI-VALIDATION.json confirms Grand Piano 3d/Warm Pad in review,
performance strips, keyboard-range accessibility labels and saved session data.
The separate missing-CST record verifies partial selected/inherited concert imports.
Historical full/recovery records describe their own earlier checkpoints.
Imported native sampler ADSR editing is documented in SAMPLER-ENVELOPE-EDITING.md;
its current validation record is SAMPLER-ENVELOPE-VALIDATION.json. Console/file existence, historical validation, normalized control values
or spectral tests alone do not establish complete compatibility or source DSP
sound equivalence. The external OpenNord decoder has a separate generated-binary
end-to-end check; its current dependencies must be installed before claiming a
fresh run. Physical iPad, hardware latency and prolonged live-rig soak remain
separate work and do not block Mac implementation.


Current envelope checkpoint:160 passed,12 private-fixture skips,0 final failures
across172 default entries, with the initial Core MIDI failure and isolated retry
retained. Two final focused checks also pass after strengthening reopen-audio and
invalid-edit coverage. Both unsigned Mac and Simulator artifacts pass. Native Mac
800x560 walkthrough confirms accessible envelope controls and Confirm/Discard.
See SAMPLER-ENVELOPE-VALIDATION.json for exact hashes and outcomes.

Manual main-output/shared-hall routing is now implemented for playable external
strips; see SHARED-HALL-ROUTING.md and SHARED-HALL-VALIDATION.json. The final current
checkpoint records161 passed,12 private skips and0 final failures across173 default
entries. Both corrected unsigned platform artifacts pass, and native Mac800x560
controls, Confirm/Discard, independent second-strip state and return persistence
were verified. Original initialization failures and corrected checks are retained.

The whole objective remains active. Original source-bus/send identities and
amounts are still archived rather than bound to executable destination buses.
The manual shared hall does not by itself complete source routing translation.
Next audit adapter routing evidence and add explicit reviewed mappings where
supported, without merging unrelated source buses or guessing processor parity.


27 November output-admission checkpoint: explicit unmatched or ambiguous Ableton
Live Set output targets are unresolved rather than silently routed to the app
master. Older cached library entries cannot bypass the policy. Raw input/output
and send previews remain bounded, marked and scoped; no send amount is guessed.
Known outputs awaiting samples are labeled missing assets and not active.
See ABLETON-ROUTING-ADMISSION.md and ABLETON-ROUTING-VALIDATION.json. Final outcomes:
162 passed,12 private skips,0 final failures across174 entries, with the initial
Core MIDI failure and exact-executable retry retained. Both platform artifacts pass.
Native performance warnings were observed, but the pre-import parameter walkthrough
remains unverified because picker automation lost its window binding.

This fixes incorrect admission and exposes original routing. It does not complete
executable source-bus mapping or the whole goal.

Reviewed replacement checkpoint: MainStage/Ableton import review can associate one
retained bus with the existing native Large Hall, after explicit acknowledgement
and manual native send selection. Source components stay archived. See
REVIEWED-SHARED-HALL.md for scope, rejection rules and native audio checks. Nord
review integration is now validated by NORD-SHARED-HALL-VALIDATION.json; original
topology/processor fidelity remains open.

Saved report visibility: Patch Settings compares the original reviewed shared-hall
binding with current strip configuration using layer IDs. Changed routes and
instruments, removed/unassigned sources and unavailable internal audio routes are
distinguished without rewriting provenance or claiming runtime readiness. See
SAVED-SHARED-HALL-REPORT.md.

Requirement audit found and corrected a reorder gap: learned effect bypass and
parameter controls now follow their sound through swaps and drag reorder, along
with volume assignments and pending learn targets. Global controls keep their
scope. See REORDERED-MIDI-CONTROLS.md for the reproduced failure and native checks.

Native pre-import review checkpoint: generated Ableton source/file plus collected
sample selection, nine actual instrument names, explicit routing warnings, raw
send versus prepared native send, and MainStage partial preparation/source
classification disclosures were observed in the Mac app. MainStage/Nord reviews
now show explicit intended positions; all three reviews use one selection-aware
label helper matching assembly order, including omissions and the fifteen-position
limit. See IMPORT-REVIEW-UI-VALIDATION.json for exact scope and limitations.

Nord source topology now distinguishes the shared organ chain from its downstream
rotary, retaining typed section/bus input IDs and explicit enabled To Rotary
participants. Both pre-import and saved reports show resolved source inputs as
archived topology. Report v4/session schema10 protect those relationships; native
replacement routing remains separate. See NORD-SOURCE-TOPOLOGY.md.

Nord shared organ processing now has separate, ordered effect-instance records
with stable bus-scoped IDs and the existing native control correlations. Rotary
saved-state controls have an explicit independent native proposal; missing controls
and unsupported compressor semantics remain unresolved. All shared destinations
stay archive-only and cannot become instrument-local selections. See
NORD-SHARED-EFFECT-INSTANCES.md; native shared graph execution remains open.
