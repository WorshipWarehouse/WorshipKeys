# Local backlog

Local IDs are not invented GitHub issues or external status changes.

- **LOCAL-001 — MainStage independent strips (in validation):** inspect the actual
  source, preserve one strip per recovered instrument channel, keep zones inside
  definitions, retain unresolved sources and bus scope, require explicit selection
  above fifteen, persist/reopen, preserve independent edits and play both generated
  sampler sources. Keep original bytes/hashes; no proprietary fixture commits.
- **LOCAL-002 — Complete independent strip controls:** verify mute/solo, routing,
  replacement/reordering and reusable preset behavior on real rendered strips.
  Solo behavior needs implementation/verification; do not imply it exists merely
  because mute/gain controls do. Avoid depending on unreviewed LOCAL-001 changes
  when selecting a separate local branch.
- **LOCAL-003 — Broaden deconstruction IR/report:** preserve normalized MIDI,
  effect instances/scopes, sends, nested hierarchy, source parameters and the
  requested per-component fidelity classifications. Do not flatten shared buses.
- **LOCAL-004 — Nord source adapter:** local fork inspected at `a4ee7d8`; layer
  structure exists. Reuse its decoder only with a compatible approved licensing
  boundary. Retain unresolved proprietary engines/assets. Do not copy AGPL code
  into MIT sources or invent Nord audio. See IMPORT_COMPATIBILITY.md.
- **LOCAL-005 — Ableton and other adapters:** inspect available evidence and
  evaluate required upstream projects before implementing the corresponding
  formats; no network dependency for ordinary local development.

Other retained unmerged branches cover graph transactions, startup intent, MIDI
ownership, immutable assets and Mac qualification. Their presence is not approval
to merge or a hardware qualification. Keep dependency work separate for review.

## Current recovery priority — 22 November 2026

The earlier entries above are historical planning text. IMPORT-SCOPE.md supersedes
any references to expanding Decent Sampler/SFZ or other new format work.

- Recovered: common source/definition/strip model; classified component reports;
  schema 6; MainStage generated playback; backend controls with Solo/Mute buttons
  absent; Nord decoded-envelope section adapter and explicit replacements.
- In validation: opt-in independent Nord effect control correlations and Mac build.
- Pending recovery: Ableton backend/review/scalar controls and sampler lifetime fixes.
- Pending implementation: finish concert selection and verified Ableton set/pack
  workflow, normalize supported routing without claiming unsupported behavior.
- Pending final gates: complete requirement audit, full local suite and final Mac
  artifact. External OpenNord end-to-end check needs its separate checkout/deps.


## Local checkpoint — 26 November 2026

The recovery-priority entries above describe22 November's earlier checkpoint.
Ableton preset/set/pack workflows, concert selection, source-based sound names and
per-strip sampler envelope editing now have committed local implementations and
validation records. Manual dry/shared-hall send routing has a tested implementation
and native editor; see SHARED-HALL-VALIDATION.json. No issue closure or merge is
implied by these local records.

Remaining active goal work: audit original source-bus/send bindings and processor
selection in the review/IR/runtime path, followed by a complete original-requirement
audit. Keep incompatible and proprietary processing explicit; the fixed manual
Large Hall is not arbitrary source-bus compatibility.


## Output admission — 27 November 2026

Ableton explicit unmatched/ambiguous output routes now stay unresolved; cached
conversions cannot force them to app master. Raw route/send previews and inactive
missing-asset classification are implemented and covered by native rendering and
persistence checks. See ABLETON-ROUTING-VALIDATION.json. Continue the reviewed
source-bus mapping work and qualify the native pre-import disclosure flow.

A reviewed single-source-bus replacement now has MainStage/Ableton import controls
and typed provenance; see [REVIEWED-SHARED-HALL.md](REVIEWED-SHARED-HALL.md). It is
a manual native hall approximation. Nord review now shares the control and has Store/native UI validation. Multiple
original buses and automatic source send semantics remain open.

Original-requirement audit identified a learned MIDI reorder defect. Both reorder
paths now remap sound-level, effect bypass/parameter and pending learn targets;
the pre-fix failure and corrected dispatch/audio checks are documented in
REORDERED-MIDI-CONTROLS.md. The complete requirement audit remains active.

Nord source relationships now distinguish organ shared processing from the rotary,
with typed upstream source IDs and preserved enabled To Rotary participants.
Report v4/session10 guard the new metadata. Original graph execution remains a
separate open task; the retained graph is not converted into a native hall claim.
