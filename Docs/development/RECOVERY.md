# Local source recovery — 22 November 2026

The prior local-only checkout and Git objects were stored under `/private/tmp`
and are unavailable after that directory was cleared. This checkout starts from
GitHub main `02d4087322358e1b6df3c9ca291fc1ecf741fd22` in persistent workspace
storage. Nothing has been pushed or merged during recovery.

Source edits are recovered from the saved Codex session command record. Recovery
selects reviewed Python source-edit blocks; it does not rerun historical shell
commands, hardware actions, network writes, or Git operations. The action catalog,
curated replay scripts and recovery journal live in the parent `Workspaces`
directory. They are operational records, not application dependencies.

The first recovered slice contains MainStage independent-source deconstruction,
source/definition relationships, explicit selection within fifteen positions,
missing-source placeholders, shared-bus exclusion, schema migration and generated
regressions. Nord, Ableton, subsequent source-component classification, sampler
lifetime fixes and concert work have not yet been restored. Historical development
notes are recovered records; their earlier validation does not validate this
checkout. Fresh checks are required before claiming recovery is complete.

Current owner scope is Nord, MainStage and Ableton. Decent Sampler and other new
format expansion are not part of active development. Solo/Mute strip buttons stay
removed. Backend performance behavior is retained when its recovery is verified.
The five-layer tonic engine remains independent. No hardware, sonic-equivalence,
release, physical iPad or hosted-CI qualification is claimed.

## Fresh validation of the first recovery checkpoints

MainStage: four focused checks passed, zero skips/failures. Restored backend
controls: five focused checks passed, zero skips/failures. The final combined
MainStageGuidedImportTests passed after restoring its integration assertions: both
imported sources play, transient solo follows reorder, missing-source metadata
remains visible and saving retains the arrangement. No Solo/Mute buttons were
added. Detailed results and final input hashes are in RECOVERY-VALIDATION.json.
Full regression and app artifacts remain pending until subsequent recovery.

Component reports and schema 6 are restored. Four final focused tests pass with
zero skips/failures: PerformanceDeconstructionTests, MainStageEffectSelectionImportTests,
MainStageGuidedImportTests and SessionSchemaVersionTests. They check scope, retained
versus active processor mappings, evidence requirements, instrument/effect identity,
legacy-report decoding, current-schema persistence and generated native playback.
The first replay stopped before the last two edits because its filesystem guard
blocked a Python runtime import; those edits were applied and the final tests rerun.

Nord Stage 4 decoded-envelope adapter, review UI, separate source descriptors,
explicit library replacements and original-byte retention are restored. The final
NordProgramTests passes: generated replacement instruments play through the actual
Store input path on opposite sides of the split boundary, independent edits/reorder,
preset saving and session reopen retain their structure. Three initial adapter/IR/
MainStage regressions also passed before restoring the final split assertions.
The external OpenNord checkout and dependencies are not restored yet; no fresh
end-to-end binary decoder run is claimed. Current optional decoder documentation
contains historical tested-revision evidence, distinct from this recovery run.

Opt-in Nord effect correlations are restored. Three final focused tests pass with
zero skips/failures, including real processed replacement audio, shared-bus exclusion,
slot-limit rejection and rendered absolute-delay timing. The unsigned universal
macOS Release artifact builds and passes content/document-type/architecture gates.
This checks the recovered UI compilation as well as the runtime core; no listening
or source-DSP equivalence is claimed. Ableton and sampler lifetime recovery remain.

Ableton ADG/ADV backend restored: bounded XML/gzip parsing, independent sampler
sources, internal zones, retained rack hierarchy/shared processing, copied-sample
reuse, missing-source continuation and original-byte archive. Three fresh focused
checks pass (AbletonDeconstructionTests, PerformanceDeconstructionTests and
ImportedSoundRetentionTests), including generated split-routed audio. The parser
still explicitly refuses Live sets; no pack/set playback qualification is implied.

Ableton reviewed import UI and transactional preparation are restored. Three fresh
focused tests pass (AbletonReviewImportTests, AbletonDeconstructionTests and
TransactionalImportTests), covering relative-path resolution, ambiguity refusal,
copy budgets, mid-copy cancellation, duplicate reuse, retained archive integrity,
stale review refusal, catalog-lock/concurrent-edit rollback and explicit selection
from sixteen sources without losing omitted metadata. The unsigned universal Mac
artifact passes after these final edits. Sampler scalar controls, sampler lifetime
fixes, concerts and set/pack workflows remain pending.

Ableton scalar controls and shared managed-file helpers are restored. Three focused
checks pass for source/zone gain, pan, coarse/fine pitch, explicit amplitude
stages and velocity depth, zero-zone silence, persistence and transactional import.
Bank-backed sampler runtime recipes and stopped-rollback pan invalidation are
restored without adding a new bank importer UI. NativeBankRestorationTests uses
original generated RIFF/audio fixtures to verify both bank programs, pitch/stereo,
graph addition/removal/rollback, unchanged source bytes and clean teardown. Four
affected lifecycle/importer checks pass, and the unsigned universal Mac artifact
passes. Full restored regression results are recorded below.

The separate OpenNord fork was restored at revision 67386a5. Its generated-only
end-to-end bridge test passes, and the fresh native NordProgramTests executable
accepts its seven-section envelope. No external decoder code or tables were copied
into this app. The later SoundFont bank-inventory/review UI from the lost checkout
has not been reintroduced: active feature scope is Nord/MainStage/Ableton. Existing
bank-backed runtime support is retained and tested as an internal dependency.

## Full recovered regression result

The final default runner completed all 153 Swift and 10 C programs: **151 passed,
12 skipped, zero failed**. Every skip names an unavailable optional/private
comparison fixture; none is counted as exercised compatibility. The final unsigned
universal macOS artifact passes for the same frozen source inputs. Focused bank/
Ableton checks and the external generated Nord decoder/consumer checks also pass.
See RECOVERY-VALIDATION.json for exact source hashes and result records.

This verifies the recovered import foundations and runtime changes, not the full
requested import goal. MainStage concert selection, Ableton set/pack integration
and richer supported source/routing behavior remain explicit outstanding work.
