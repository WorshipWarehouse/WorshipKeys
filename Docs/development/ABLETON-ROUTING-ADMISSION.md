# Ableton source output admission

Live Set import now checks an explicitly declared audio output before preparing
playable instruments. When that declaration is present, only the observed
`DeviceChain/AudioOutputRouting/Target` value `AudioOut/Master` is admitted by this gate. Other explicit targets remain silent unresolved sources until their
destination has a reviewed translation. Repeated output declarations, repeated
or missing explicit target values, and unknown/cyclic parent groups are refused.
Explicit output declarations on parent groups are checked too.

An older imported library entry cannot override a newly detected routing issue.
It stays in the library unchanged, but is not automatically reused as though the
source output were translated. Healthy instruments in the same set can still be
prepared, placed on separate strips, saved and played. The original compressed
or plain source bytes remain retained; this change does not rewrite existing
saved performances or delete earlier reusable instruments.

## Review data and scope

Each instrument review includes Track output and source sends. Non-instrument
contexts retain their own routing preview at shared-bus or master scope. The
preview records source track/group IDs, input/output target strings and display
labels, send-entry counts, raw send-entry types/IDs and recorded Manual values.
These are source fields, not inferred return-track relationships or native gain
units. In particular a raw source send number is never copied to the native
shared hall send automatically.

Preview values are bounded to 2,000 characters and the first 24 send entries. Any
truncated value has a visible marker and large lists have an explicit preview
limit. The complete source XML remains in the hashed archive. Execution must
never use a truncated preview as an authoritative routing identifier.

An explicit master target with a prepared instrument is an approximate mapping
to editable strip controls. It is not source master-processor compatibility.
A known output waiting for samples is classified as missing assets and not active.
Reports distinguish prepared settings from runtime readiness. Existing files
without an output declaration retain their legacy strip behavior, while the
routing component is explicitly marked unverified/archive-only. Standalone
ADG/ADV presets have no Live Set track-output declaration and are unaffected.

## Evidence and limitations

The authorized local Live 10.1.42 metadata records one MIDI track with
`AudioOut/Master` and an empty Sends container. Read-only inspection preserved
its bytes. That file has no recoverable instrument devices; it does not verify
positive send values, return-index semantics, track/group output relationships
or source audio equivalence.

AbletonRoutingAdmissionTests uses generated source metadata/audio to exercise
master and unmatched external/track/none-shaped strings, repeated/missing output declarations,
parent output refusal, legacy no-declaration reporting, retained return context,
bounded marked previews, missing-asset classification, cached-entry refusal,
unchanged source/library bytes, save/reopen, healthy native rendering and silent
unresolved sources. Related Live Set, pack, deconstruction and naming regressions
exercise the surrounding import flow. See ABLETON-ROUTING-VALIDATION.json for final
outcomes and exact source hashes.

The generated unmatched strings do not establish their encoding semantics in a real
Live Set. Only the observed master target is admitted by this change.

Shared-bus/send execution remains active goal work. The native manual hall from
SHARED-HALL-ROUTING.md is not a substitute for arbitrary imported bus graphs.
