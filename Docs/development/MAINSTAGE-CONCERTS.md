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
otherwise readable. Missing selected or inherited CST files become explicit
metadata-backed unresolved sources; healthy channels continue through review and
conversion. Standalone patches use the same missing-CST handling. The descriptor
hashes the actual original declaring metadata, with its real retained file path;
it does not claim a hash or original bytes for a nonexistent CST. The original
concert manifest keeps the missing channel's declared origin. Missing buses remain
nonplayable shared contexts. A numeric channel ID alone cannot establish a missing
instrument's output/master role. Unsafe references, symbolic links (including
dangling links), nonregular files, oversized documents and archive I/O failures
still refuse preparation instead of masquerading as missing assets. Repairing the
original and preparing a new archive can resolve the source; old retained snapshots
remain unchanged. Original sample dependency gaps retain the existing partial-
conversion/missing-source workflow.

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


## Missing-CST preservation and compatibility

`Channel.sourceMetadataFile` is an optional conversion-report field. It identifies
the actual file to which `sha256` belongs when the CST is unavailable. For concerts
this is the untouched `Original.concert/<node>/data.plist`; for a standalone patch
it is its original `data.plist`. The common source descriptor uses that same real
file and hash. Its instrument component is classified as missing required assets;
no sampler definition, CST bytes or active fallback instrument is created.
Existing reports without this field keep their CST-digest interpretation, and the
existing unresolved reason prevents older readers from activating these sources.
No session schema change is required.

The missing-leaf path check resolves the containing directory consistently before
appending its name. Foundation on the test Mac resolved an existing `/private/tmp`
parent to `/tmp` while leaving a nonexistent leaf unresolved; comparing those two
representations incorrectly reported an escape. Parent canonicalization handles
that alias while existing regular-file/symlink and root-containment checks remain
in force. Missing-file classification accepts only Cocoa's specific no-such-file
errors. It never converts size, permission, write or containment errors into a
missing-source success.

The extended generated concert regression verifies selected/inherited missing CSTs,
known bus scope, two healthy converted instrument strips and independent native
audio, exact original declaration hashes, tamper refusal, report/session round trips,
standalone patch retention, absent bytes in the retained snapshot, existing/dangling
symlink and nonregular-file refusal, and repair/retry. No vendor fixture is used.


Fresh missing-CST validation: six affected regressions pass, and the complete
default suite reports156 passed,12 private-fixture skips and0 failures. The
unsigned universal Mac artifact passes. MAINSTAGE-MISSING-CST-VALIDATION.json
records exact input hashes and the final checks; earlier concert validation
records describe their own historical checkpoints.
