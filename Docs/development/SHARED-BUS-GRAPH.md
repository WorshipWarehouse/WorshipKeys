# Native shared bus graph — 27 November 2026

This checkpoint replaces the executable one-chain restriction with an explicitly
authored feed-forward graph. It does not activate archived vendor processors or
claim that native processors match their sound. The full import goal stays active.

## Model and limits

SharedProcessingGraphPlan contains stable-ID stages and explicit source/destination
stage-ID connections. Each stage has an ordered ImportedRack, a post-processor
return level, independent main-output enable, and stable layer-ID input sends.
An upstream stage can send its processed output onward while having no direct
main return. Another strip can enter the downstream stage directly. No processor
is duplicated per input and no bus becomes a playable instrument strip.

Admission permits 1–8 stages, up to 12 native units per stage and 48 in total,
at most 15 distinct layer inputs per stage and 56 distinct stage links. Unknown,
self and duplicate links, nonfinite/out-of-range levels and cyclic topology are
rejected before mutation, including zero-level cycles. Kahn traversal verifies
the complete directed graph. Unsupported racks/macros/controller semantics retain
the previous explicit rejection. A source exceeding these bounds must remain
reported for review; this backend does not discard or merge source buses.

Session schema 12 introduces Patch.sharedProcessingGraph. The schema 11 singleton
field is retained as a legacy read/write shape and exposed through one effective
plan. Both authorities cannot coexist. Older sessions retain their absent-stage
or singleton semantics; graph/main-output additions cannot claim an older schema.
Patch duplication and portable-import collision resolution remap both stage links
and layer input references. Original source IDs remain unchanged.

## Native ownership and lifetime

SharedAudioGraph owns one ImportedAudioGraph per stage, stage return/main mixers,
link mixers and a final output sum. Each instrument voice owns its own send mixer
per active stage. Tonic channel 15 cannot enter that matrix. The graph is prepared
and connected only on the control thread through existing graph transactions.
No new work is added to render callbacks. Level/parameter/main-return edits reuse
existing graph nodes. Adding/removing stages or links uses structural rollback.

After sampler restoration, authored stage/link/send mixer levels are reapplied.
Rollback restores the prior plan, node routes, processor configurations and send
matrix; currently active stage nodes remain protected from tail-cap eviction.
A replaced connected graph is retired as one bounded tail unit, with all internal
links retained so an upstream reverb tail still traverses its downstream stage.
External input sends are disconnected before retirement. Global Panic resets
active processors and silences retired graphs. Removing the graph does not expose
a dry audio bypass. Empty and external-MIDI strips cannot send internal audio;
late instrument installation reapplies the saved matrix.

## Patch Settings

Shared Buses lists stages separately, reusing the per-bus Confirm/Discard draft
editor for processors, sends, return and main-output enable. Adding a bus creates
a silent zero-send native Gain chain. Removing one explicitly also removes its
incoming/outgoing connections. Connection levels apply immediately; new links
require Connect Buses and invalid candidates are disabled. Patch locks gate
writes. These are native authored choices, separate from source import reports.

## Evidence and limitations

SharedBusGraphTests uses original generated PCM through the real offline engine.
It checks serial and direct downstream paths against analytic gain, independent
link controls, concurrent main and downstream returns, processor sharing, tonic
isolation, malformed graph refusal, control and structural rollback with retained
playback, late voice attachment, layer reorder, stage/layer ID remapping through
duplicate/share/restart, and connected tails/Panic. SharedBusBranchingTests also verifies coherent multi-upstream/direct summing,
serialized order independence, actual native rendering at eight stages and 48
processors, and exact schema-11 singleton migration. Existing singleton and saved
stage tests remain in the gate with revised native mixer node counts; the two
additional per-stage routing mixers do not create additional processors.

The focused native and adjacent checks, platform builds, full regression counts,
and remaining visual/hardware evidence are recorded in SHARED-BUS-GRAPH-VALIDATION.json.
Native UI access succeeded for this build. In an isolated generated session,
native AX controls and 800×550 screenshots verified bus drafts, Discard, Confirm,
processor reordering, connection edits, cyclic/valid connection admission, adding
and removing a third bus, dismissal of an unconfirmed edit and patch-lock gates.
Saved JSON was checked against the visible committed state. Coordinate/scroll
helpers were unavailable for the untitled sheet; AX activation and the scroll bar
worked. This is not a full VoiceOver, keyboard-focus or viewport qualification. Actual source-effect selection/bindings and import activation,
whole-app master scope, reusable strip-preset shared dependencies and final
end-to-end acceptance still require work. Hardware latency, physical iPad,
long live-rig soak and source sonic equivalence remain unverified.

Final complete gate coverage: 168 passed, 12 private-fixture skips and no failures
across the 180-entry default Swift/C plan. Twelve focused passes were reused in
the 179-entry regression run against the same fresh core; the added branching
and capacity test completed the final 180-entry plan without changing native
sources or existing test bodies. Input hashes and result origins are recorded.
The universal macOS and iOS Simulator artifact gates passed. Reproduce the normal
complete gate with `python3 Tests/run-local-library.py . <outside-checkout-dir>`.
