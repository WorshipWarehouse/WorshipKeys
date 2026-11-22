# Local development progress

20 November 2026. Local-only workflow: no pushes, PR creation, hosted checks or merges.

## LOCAL-001 — MainStage independent-strip deconstruction

Branch: `codex/local-multistrip-deconstruction`, based on verified locally available
`02d4087`. Earlier feature/qualification branches remain separate and unmerged.
Implementation and final validation are in progress; no overall compatibility or
release qualification is claimed.

The actual MainStage parser/converter now feeds a common source/definition/strip
report. Review all instrument channels, choose at most fifteen explicitly, retain
missing sources as silent placeholders, and keep identified bus channels out of
the playable strip list. Save the original report with the patch and remap its
strip links when duplicating. Schema 5 protects that report from schema-4 readers;
schemas 1–4 still migrate through exact-byte recovery.

The initial focused run passed MainStageLayerAssemblyTests,
MainStageGuidedImportTests and SessionMigrationTests (3 passed, 0 skipped/failed).
The generated guided fixture played both recovered sampler channels through the
real AudioController and saved an imported strip as a reusable sound. Final broad
checks/builds are recorded in TESTING.md when they finish.

This is a bounded MainStage `.patch` slice, not all requested formats or routing.
Remaining work: complete richer per-component classifications and routing IR;
verify user-facing solo behavior; integrate Nord/Ableton adapters; implement other
requested formats; qualify shared buses and actual-device performance.
