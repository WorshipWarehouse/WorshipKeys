# Nord source processing relationships

The independently authored data consumer now retains typed `upstreamSourceIDs`
on shared/master source descriptors. These are **archived source relationships**,
not enabled native sends, processors or verified hardware routing. Instrument
sources cannot declare bus inputs. Validation requires known, distinct input IDs,
no self-inputs, bounded edge counts and a feed-forward interpreted graph. Nil
inputs mean no interpreted topology was supplied; an explicit empty list means no
inputs were found in the decoded program for that stage.

## Source evidence and mapping

The inspected clean WorshipWarehouse OpenNord fork is revision
`67386a5cc37dd6cb9fc43cf146b303ef05c568cd`. Its
`src/lib/ns4/fx-panel.ts` (`organFxUnits`, `sentToRotary`, `fxGroups`) distinguishes
one chain shared by organ layers from the downstream rotary stage. It also models
an enabled piano/synth Amp/EQ mode `TO ROTARY` as a rotary participant. This is a
source-model observation, not an independent measurement of a physical Nord.

The application uses the exported envelope:

- Decoded organ sections feed the retained **Organ shared effects** descriptor
  when non-rotary organ effect fields exist.
- A decoded rotary object produces a separate **Shared rotary** descriptor with
  its own original parameters. Its inputs include the organ effects descriptor,
  or the decoded organ sections directly if no preceding chain was supplied.
- Explicitly enabled piano/synth `TO ROTARY` assignments add their section IDs to
  the rotary inputs. Disabled assignments do not add a connection. The application
  does not invent a rotary descriptor if its source parameters are absent.
- Inactive sections retain their source connections; saved-scene activation remains
  a separate strip/source setting. Omitting a section at import does not rewrite
  the original graph.

Source instrument and bus IDs derive from original program identity and section or
stage identity. Repeated preparation, authorized replacements and native hall review
retain those IDs. Instrument sample zones remain inside their definitions. Splitting
the two shared stages neither consumes playable/tonic slots nor duplicates an effect
onto child strips. Their original parameters remain archive-only.

No AGPL decoder implementation or tables were copied into the app. The separate
local decoder and its existing licensing boundary are unchanged; see NORD-DECODER.md.
Complete original binary and exported envelope bytes remain retained and hashed.

## Persistence and review

Report version 4 carries interpreted source inputs; versions 1–3 require those
fields to be absent. Session schema 10 prevents older readers from silently dropping
the new relationships on save. Older sessions/reports remain readable without
inventing edges. Existing version-3 native hall reviews remain valid. Version-4
hall reviews preserve their original source graph and restore version 4 on removal.
Malformed report/version combinations and cyclic interpreted graphs are refused.

Pre-import and saved component reports resolve input IDs to names and decoded
section labels. They explicitly say **Archived source inputs** and keep native
route review separate. A user-selected hall replacement is still an approximation;
it does not execute the organ chain or rotary graph.

## Verification and remaining work

NordProgramTests covers two organ sections sharing a chain, chain-to-rotary routing,
enabled piano routing, disabled synth routing, parameter scope, inactive sections,
omissions, stable IDs and save/reopen. PerformanceDeconstructionTests covers missing,
duplicate, self and cyclic references, report-version guards, old reports and native
hall review/removal without topology loss. Existing Nord effect and audio tests
continue to cover explicit substitutes through the actual native engine.

Fresh external decoder/consumer checks and native review observations are recorded
in NORD-SOURCE-TOPOLOGY-VALIDATION.json. Executable shared organ/rotary processing,
source send units, arbitrary original buses and measured Nord sonic equivalence
remain unresolved. This is normalized, visible source information rather than a
claim that archived processing is playable.

Validation checkpoint: the broad suite recorded 164 passes and 12 private-fixture
skips across 176 entries, retaining the MIDI client failure and exact-executable
retry. After moving the source-count guard ahead of graph traversal, a rebuilt
core passed five final relevant checks with the real-decoder envelope enabled.
Both final unsigned artifacts pass. Native Mac review confirms both separate
stages and readable resolved input names; original graph execution remains open.
