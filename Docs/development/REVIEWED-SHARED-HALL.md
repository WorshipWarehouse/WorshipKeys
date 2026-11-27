# Reviewed source-bus replacement

The import review for Nord, MainStage and Ableton can assign **one retained source bus**
to the existing shared native Large Hall. This is a manual approximation, not an
automatic source-routing translation or a verified recreation of the original
processor. Users choose playable inputs, set native normalized send levels, and
acknowledge the approximation before applying it. Vendor send units are never
copied automatically. Source effects and parameters retain their original scope
and archive destination; no duplicated strip insert is invented.

`PerformanceDeconstruction.reviewedSharedHall` records the source bus ID, fixed
native destination, input source IDs, native levels, acknowledgement, and prior
routes. Report version 3 requires session schema 9 so older readers cannot silently
discard the binding. New reports without a binding remain version 2; legacy reports
and absent routing fields retain their existing defaults.

Applying review changes only prepared strip routes. Removing review restores exact
prior routes, including absent optional settings. Removal and assembly refuse a
prepared strip whose routing changed after review. Unknown, unresolved, noninstrument,
nonfinite, out-of-range and duplicate inputs are rejected. One native destination
cannot accept a second binding; an unrelated existing prepared send also prevents
binding. MainStage revalidates the unbound baseline against the source/library before
assembling the reviewed plan. Ableton retains its existing library-content and
archive-digest checks.

The bus consumes no sound or tonic position. An explicitly omitted input remains in
the report's review provenance but has no voice or send. After import, normal strip
route editing remains independent; the report describes the accepted import review,
not a claim that later edits still match its levels. The native hall return is a
performance-wide destination and retains the existing shared return control.

## Checks

- `PerformanceDeconstructionTests`: exact reversal, independent levels and gains,
  unchanged source definitions/components, malformed bindings, second-binding
  refusal, later-edit refusal, omitted inputs and saved session round trip.
- `ReviewedSharedHallWorkflowTests`: two generated sampled instruments pass through
  deconstruction/assembly and the actual offline native graph; both produce finite
  audio and hall tails through one shared destination. Editing one route preserves
  the other strip. Saved routes and original bus scope/provenance survive decoding.
- Existing `StripRoutingTests` cover the underlying shared graph, audition, return,
  panic, presets, restoration and rollback. `AbletonRoutingAdmissionTests` continue
  to reject unmatched source outputs instead of inventing a playable destination.

## Remaining scope

Nord program review uses the same binding control. Changing a Nord replacement or
selected effect while a binding is active requires removing the binding first.
Assembly revalidates the unbound plan against the current source/library, applies
the accepted routing, and retains exact original/exported program bytes.

No claim is made for
multiple arbitrary source buses, original processor sonic equivalence, automatic
send-unit conversion, group summing, sidechains, feedback, or nested routing. Those
remain visible source limitations. Native UI interaction and the full default suite
must be recorded separately from successful compilation and narrow tests. This
slice does not complete the broader import/deconstruction goal.

Validation on 27 November 2026: the complete default suite records 163 passes, 12 private-fixture skips and zero final failures across 175 entries. One Core MIDI initialization failure and its exact-executable isolated retry are retained. Both unsigned platform artifact gates pass. See REVIEWED-SHARED-HALL-VALIDATION.json for hashes, logs and limitations.

Nord integration validation: four focused and eleven affected regression checks
pass on the updated core; both unsigned platform artifacts pass. The native
780×760 Mac walkthrough verified source selection, authorized replacement,
acknowledgement gating, an accessible 0.60 send, Apply/Remove/reapply, successful
assembly, one playable strip and no duplicated insert. Saved JSON independently
confirms the binding and route. See NORD-SHARED-HALL-VALIDATION.json. The previous
complete-suite result above describes its earlier checkpoint; it was not rerun
in full for this delta.
