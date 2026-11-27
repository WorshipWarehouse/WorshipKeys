# Saved native shared processing — 27 November 2026

This checkpoint connects the native shared-stage backend to an explicitly authored
patch chain. It does not automatically activate source proposals or establish
source effect equivalence. The full deconstruction goal remains active.

## Data and playback

Patch.sharedProcessing is an optional SharedProcessingStage: UUID, name, ordered
ImportedRack, return level and per-layer UUID/level inputs. It stores up to fifteen
input relationships and at most twelve native processor units in a pure audio
rack. Instrument branches, macros and MainStage controller/velocity semantics
are rejected. It does not contain sample payloads or create tonic inputs.

Session schema 11 makes the new audible semantics explicit. Schemas 1–10 migrate
with no shared chain. New stage data claiming an old version is invalid; future
session versions retain the existing named refusal/recovery behavior. Stage
validation runs before a candidate is saved or activated. Existing atomic session
and previous-copy recovery paths remain authoritative.

Layer UUIDs bind sends across strip swaps and drag reordering. Patch duplication
creates a new stage UUID and remaps input UUIDs to the duplicated layers. Replacing
a strip identity updates its input relationship. Empty or external-MIDI positions
retain their authored relationship but cannot send internal audio. A reused sound
strip preset does not currently carry this patch-level chain; it is saved with
the performance patch.

Store installs the shared graph within the existing patch graph batch before
loading voices. AudioController reapplies desired sends after every successful
voice configuration, including asynchronous AU completion. Late callbacks retain
the existing operation/patch/layer guards. Shared sends use post-fader/pan audio.
A graph transaction restores the desired send values after mixer reconnection;
rollback restores the previous cached plan and send levels. Tempo changes update
the shared processors. Global Panic resets active processing and retired tails.
Patch recall without a chain closes its return and sends. Removal does not turn
shared input into an unprocessed dry bypass.

## User controls

Patch Settings provides a named shared-chain editor. Its draft includes return,
strip sends, processor type/order/enabled state and native parameter values.
Confirm publishes only after runtime acceptance; Discard or closing the editor
leaves the saved chain and playback unchanged. Patch locks disable writes, and
patch identity resets draft ownership. The controls identify post-fader sends,
independent tonic, separate strip direct-output settings and explicit source
translation. Nested audio routing is retained and labeled when present.

## Evidence and remaining work

SavedSharedProcessingTests uses generated PCM and actual offline native rendering
to verify independent sends, strip swaps, duplicate identity remapping, JSON
round-trip, old-schema defaults, rejected invalid/faulted changes, replacement
identity, Store restart, patch recall and removal. It also checks actual retained
playback after a rejected graph edit. Portable sharing now remaps destination
references and the shared-stage identity when imported copies collide with
existing library IDs. A generated regression reproduced invalid import before
the remapping fix, and verifies shared-send integrity after import and reopening. SharedProcessingHostTests and the schema and
migration suites pass in the initial focused run. Final runs and interactive UI
observations are recorded in SAVED-SHARED-PROCESSING-VALIDATION.json.

The current executable model contains one shared chain. Multiple independent
buses, bus-to-bus routing, source-specific import bindings, master scope, snapshot
stage controls, and reusable strip preset dependencies require more integration.
No original Nord organ-chain/rotary graph or arbitrary MainStage/Ableton bus graph
is silently collapsed into this chain. Source reports retain those relationships
and unsupported controls. Physical iPad, hardware latency, live-rig soak and
source sonic equivalence remain unverified.

The initial pre-sharing-fix full suite completed with 166 passes and 12
private-fixture skips. Both initial platform artifact gates passed. Native UI
selection then returned cgWindowNotFound for the exact running build and Finder;
the isolated app was sampled in its event loop and closed by its verified PID.
No editor interactions or screenshots were possible, so the visual workflow is
unverified. Final checks after the portable identity fix are recorded separately.

Final checks after the portable identity fix: 6 focused checks passed. The complete
default Swift/C plan finished with 166 passed, 12 private-fixture skips and no
failures, reusing those six results against the same final compiled core and
checking all source/test input hashes remained unchanged. The final universal
macOS and iOS Simulator artifact gates passed. No hardware or visual UI claim is
implied by these results.
