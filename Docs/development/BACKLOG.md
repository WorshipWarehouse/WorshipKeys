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
