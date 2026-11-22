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

The latest naming validation in IMPORTED-SOUND-NAMES-VALIDATION.json records157
passed,12 private-fixture skips and0 failures across159 Swift and10 C entries,
with exact input hashes. One Core MIDI client-creation failure passed an isolated
same-executable retry; the remaining suite resumed against the unchanged core.
The initial failure remains in the evidence. The universal Mac artifact passes.
IMPORTED-SOUND-NAMES-UI-VALIDATION.json confirms Grand Piano 3d/Warm Pad in review,
performance strips, keyboard-range accessibility labels and saved session data.
The separate missing-CST record verifies partial selected/inherited concert imports.
Historical full/recovery records describe their own earlier checkpoints.
Imported sampler ADSR is still read-only in SoundSettingsControls/StageKeysSamplerControls,
so the requested editable envelope surface remains incomplete. Console/file existence, historical validation, normalized control values
or spectral tests alone do not establish complete compatibility or source DSP
sound equivalence. The external OpenNord decoder has a separate generated-binary
end-to-end check; its current dependencies must be installed before claiming a
fresh run. Physical iPad, hardware latency and prolonged live-rig soak remain
separate work and do not block Mac implementation.
