# MainStage concert selection

Choose Import Sounds → MainStage and select a `.concert` package, or drop that
package into the app. Choose one performance from its concert/set hierarchy and
select **Review Selected Performance**. This retains the full original concert
before dependency discovery. Review channel/effect choices, convert supported
instruments, then create a patch with reviewed independent strips.

A leaf performance is an explicit alternative. Its concert/set parent channels
are retained in hierarchy order, followed by that performance's channels. Other
leaf patches are not automatically layered. Selected and inherited instrument
channels become independent strips through the existing MainStage conversion
pipeline. Identified auxiliaries and master/output/metronome contexts remain
separate archived components, not playable positions or duplicated inserts.
An instrument record takes precedence over an output-like numeric channel ID.
Repeated inherited channel UUIDs remain unresolved until alias/override behavior
can be translated; they do not create duplicate active instruments.

The archive holds `Source.patch/Original.concert` with every original regular
file byte-for-byte, a manifest of hashes/hierarchy/origins, byte-identical selected
CST copies with collision-free names, and a derived metadata view. The derived
view is distinct from the original concert. Before conversion, the original
inventory and hashes are rechecked; changed retained files refuse publication.
A retry searches the nested retained concert for its included instruments and
samples. External dependencies still require authorized source/sample locations.

Scope/hard limits: the observed `Concert.patch`/`nodes` hierarchy, 1024 nodes,
32 hierarchy levels, 128 combined channels, 4096 file/directory entries, 16 MB
per serialized document, 128 MB hierarchy metadata, 2 GB per archived asset and
4 GB total archived bytes. Unsafe paths, symlinks, excessive depth, stale previews,
copy-limit failures and cancellation are refused without publishing a partial
archive. Invalid alternatives remain visible when their parent hierarchy is
otherwise readable. A selected performance with missing/unreadable CST files
cannot yet be prepared; original sample dependency gaps retain the existing
partial-conversion/missing-source workflow.

Parent patch controls, unrecognized alias/override semantics, shared sends,
master processing, scene switching, unsupported engines and source DSP remain
archived/unresolved. Metadata retention is distinct from playable translation.
This is not full MainStage concert or sound equivalence. No Solo/Mute strip
buttons were restored. The separate tonic engine remains independent.

## Evidence

Five final focused tests pass: MainStageConcertTests, MainStagePatchTests,
PerformanceDeconstructionTests, MainStageGuidedImportTests and
TransactionalImportTests. Generated fixtures cover explicit alternatives,
inherited scope, master/bus exclusion, stable file origins/hashes, malformed
alternatives, duplicate UUIDs, stale review, traversal/copy bounds, cancellation,
retained-source tampering/refusal/retry, discovery/conversion review, independent
edits/preset saving, persistence and actual independent native sampler playback.
The final unsigned universal macOS artifact also passes.

A separate read-only probe of MainStage 5.0's installed **Two Keyboards** template
found four parent channels and two child channels in **Electric Piano and Synth**.
Root metadata SHA-256:
`f96990351905457c2fba7e497ec94967c2a6a164dd0ca13c5b4941c2282169b0`.
Only hierarchy metadata was inspected; no vendor preset/audio was committed or
used as an automated public fixture. This observation supports the hierarchy
schema, not sound/routing equivalence. See MAINSTAGE-CONCERTS-VALIDATION.json for
fresh results and input hashes. Full-suite recovery results in RECOVERY-VALIDATION
precede this feature; they are not mislabeled as a full rerun of this change.
