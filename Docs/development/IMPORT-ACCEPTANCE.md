# Import acceptance evidence

Active scope: Nord, MainStage and Ableton; macOS first. The owner removed
Solo/Mute strip buttons after the original request. Backend control regressions
remain relevant. This table identifies evidence, not a claim of complete parity.

| Requirement | Current automated evidence | Remaining scope |
| --- | --- | --- |
| Independent instruments become separate strips | MainStageGuidedImportTests, NordProgramTests, AbletonDeconstructionTests | MainStageConcertTests covers bounded concert alternatives; AbletonLiveSetTests covers bounded set sources; AbletonPackWorkflowTests covers explicit ALP alternatives and retained-parent integrity |
| Zones remain inside an instrument | MainStageLayerAssemblyTests, AbletonDeconstructionTests, AbletonSamplerControlTests | Unsupported source-specific mapping semantics remain explicit |
| Splits/layer assignments and levels | MainStageGuidedImportTests, NordProgramTests, AbletonDeconstructionTests | Nord partial/disjoint/crossfade topology remains unresolved |
| Independent edits and volume | Same format tests, MainStageConcertTests, StripSoloTests | More source-specific parameter translations |
| Effect scope and source/destination mapping | PerformanceDeconstructionTests, NordEffectMappingTests | Shared/master playback routing remains unsupported and archived |
| Shared processing is not duplicated | Same component/Nord tests, AbletonDeconstructionTests | Do not equate archived topology with executable sends |
| Missing sounds permit partial import | MainStageGuidedImportTests, MainStageConcertTests (missing selected/inherited CSTs), AbletonReviewImportTests, NordProgramTests | Real-source dependencies are local, never public fixtures |
| Save/reopen and reusable instruments | Format tests and reviewed Store tests | Portable report sharing is explicitly refused pending policy |
| One strip edit does not mutate another | Format tests, StripSoloTests | Source envelopes/filters/MIDI coverage is bounded by adapter |
| Actual audio, not only parsing | Generated format render tests and AbletonSamplerControlTests | Original proprietary engines/assets and DSP equivalence unverified |
| Fifteen-source explicit selection | MainStageLayerAssemblyTests, AbletonReviewImportTests | All omitted-source metadata remains retained |
| Independent tonic engine | StripSoloTests and existing TonicPadTests | Physical hardware qualification is separate |
| Original bytes and transactional writes | Format tests, AbletonReviewImportTests, AbletonPackWorkflowTests, TransactionalImportTests | Crash-orphan staging ownership journal not implemented |
| Per-strip shaping controls | SoundSettingsControls, Editors and generated strip/audio tests | Imported sampler ADSR is displayed read-only; editable per-strip envelope overrides remain required |
| Runtime resource restoration | NativeBankRestorationTests, GraphCompletionFailureTests, SamplerBoundaryRegressionTests | No new bank-import UI or format expansion requested |

The recovery validation JSON records fresh focused results and exact inputs.
The fresh complete local suite on code commit0183c61 reports156 passed,12 private
fixture skips and0 failures across158 Swift and10 C entries, including the ALP
workflow. The unsigned universal Mac artifact passes for that same code.
IMPORTERS-FULL-VALIDATION.json records individual outcomes and source/test hashes.
The generated native Mac walkthrough in ABLETON-PACK-UI-VALIDATION.json confirms
explicit alternatives, strip review and distinct performance strips. The subsequent missing-CST fix has separate focused evidence and a fresh full run
in progress; this recorded checkpoint is not a claim to cover untested edits.
Imported sampler ADSR is still read-only in SoundSettingsControls/StageKeysSamplerControls,
so the requested editable envelope surface remains incomplete. Console/file existence, historical validation, normalized control values
or spectral tests alone do not establish complete compatibility or source DSP
sound equivalence. The external OpenNord decoder has a separate generated-binary
end-to-end check; its current dependencies must be installed before claiming a
fresh run. Physical iPad, hardware latency and prolonged live-rig soak remain
separate work and do not block Mac implementation.
