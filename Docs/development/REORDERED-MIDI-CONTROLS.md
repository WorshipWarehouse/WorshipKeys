# Learned MIDI controls follow reordered strips

The original import requirement includes independent strip reordering and MIDI
mappings. The requirement audit found that `moveLayer` and `reorderLayer` moved
legacy/modern volume assignments, but effect bypass and parameter assignments kept
their old positional target. Moving a sound could therefore make a controller edit
another sound with the same effect type, or make it stop working when the old slot
had a different effect.

Both paths now use one positional mapping for legacy volume assignments, all
sound-specific `MIDIControlTarget` cases, and pending learn targets. Effect slot,
effect type and parameter identity are retained. Master, modulation, sustain,
patch navigation, panic, tonic and snapshot targets retain their original scope.
Existing snapshot ordering and stable source-to-layer IDs are unchanged. No saved
format migration or new MIDI protocol is involved.

`ReorderedMIDIControlsTests` failed against the pre-fix core at “Swap must move
learned bypass with its sound.” The fixed test covers swaps with empty and populated
positions, drag reordering and shifted neighbors, legacy/modern assignments, pending
learn, actual Store MIDI event dispatch, isolation between same-kind effects,
bypass, parameter extrema, volume, finite native sampler audio and saved mappings.
The generated fixture is validated before use. An initial fixture mistakenly used
the same CC in both legacy and modern maps; this was corrected to separate CCs.

These are deterministic Store dispatch and native-render checks. The full default
suite separately includes virtual CoreMIDI protocol/input tests. A physical keyboard
power-cycle, firmware behavior and hardware latency are not inferred from these
checks. Final outcomes and hashes are in REORDERED-MIDI-CONTROLS-VALIDATION.json.

Final validation: 164 passes, 12 private-fixture skips, zero final failures across 176 default entries. The initial MIDI client failure and isolated exact-executable retry remain in the evidence. Six affected checks and the final strengthened populated-swap test pass. Both unsigned platform artifact gates pass.
