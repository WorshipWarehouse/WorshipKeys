# Saved source-to-hall review

Patch Settings → Imported Sources now shows the accepted shared-hall replacement
alongside the original component report. The summary identifies the source bus,
native Large Hall destination, original source names and reviewed native send
levels. It compares those values with the current strip names, positions and
main-output/send settings without rewriting the original import report.

Assignments follow `destinationLayerID`, so moving a strip does not lose its source
mapping. Duplicated patches use the existing layer-ID remapping. A report can show
no assigned strip, a removed strip, a strip without an internal audio instrument,
a matching configured route, a changed route, or a changed instrument definition.
Renaming a strip and changing its volume do not misidentify its original source or
falsely claim that its send changed. An unassigned source is not assumed to have
been deliberately omitted at import: later operations can also remove mappings.

This is a read-only comparison of saved document configuration. It does not claim
that an audio resource has loaded, that the audio engine is running, or that the
native hall recreates the original processor. No saved schema changes, new source
payloads, inferred send units, or runtime graph changes are introduced.

`PerformanceDeconstructionTests` covers reordered and duplicated IDs, independent
current/original names, gain-only edits, changed sends, replacement definitions,
missing instruments, MIDI-only destinations, removed strips, unassigned inputs,
legacy reports, and unchanged provenance. Native import rendering and persistence
continue to be checked by the existing workflow tests. Final validation and UI
observations are recorded in SAVED-SHARED-HALL-VALIDATION.json.
