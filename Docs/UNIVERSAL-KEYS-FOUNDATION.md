# Universal Worship Keys foundation proposal

18 November 2026 · Review draft · Product name and `.ukpack` extension provisional.

Current execution policy: macOS first, per [the project guide](https://github.com/WorshipWarehouse/UniversalWorshipKeys/issues/40). Physical iPad development and qualification are deferred; Mac criteria close on Mac evidence. Preserve existing mobile code and applicable compilation checks.

This document implements the blueprint's first architecture assignment, not its entire roadmap. No app identity, release status, persisted format or audio behavior changes here. The Swift package in `Proposals/UniversalKeys` is an executable contract experiment outside the app targets. Review architecture and migration before adopting it. It is deliberately incomplete and is not a package installer or a new playback engine.

## Evidence and present architecture

Audit inputs: `README.md`, `project.yml`, `Docs/PARITY-STATUS.md`, `Docs/CONVERSION-STATUS.md`, `Docs/RELEASE-ISSUES.md`, `Docs/RELEASE-CI.md`, and the source/test owners below. These are repository observations, not current GitHub issue-state verification or independent hardware qualification. The blueprint's issue numbers are carry-forward references, not new completion claims. No vendor research or asset inspection was necessary for this proposal.

| Current owner | Observed responsibility | Decision / proposed boundary |
| --- | --- | --- |
| `StageKeysApp.swift`, views, `Store.swift` | Scene, editing, state, dispatch and orchestration | Retain UI and store; extract commands incrementally into PerformanceCore after behavior tests |
| `Models.swift`, `ChannelSettings.swift` | Codable layers, processing, patches, snapshots and schema gates | Retain legacy decoder; introduce InstrumentModel through adapters |
| `AudioController.swift`, `ExternalInstruments.swift` | Engine lifecycle, hosted instruments and graph mutation | Retain implementations; AudioRuntime owns graph admission and retirement |
| `BuiltinEffectUnit.swift`, `ImportedAudioGraph.swift`, `Synth.c/.h`, `CreamCoat.c`, `Bridge.h` | Native and translated DSP, C interface | Retain; DSP boundary exposes bounded parameter events and buffers |
| `MIDIInput.swift`, `MIDIFXProcessor.swift`, `MIDIAudioTimeline.swift`, `ExternalMIDIOutput.swift` | Input ownership, transforms, timing and destinations | Retain; PerformanceCore owns musical routing, platform adapters own endpoints |
| `EXSNative.swift`, `StageKeysSampler.swift`, `MainStagePatch.swift`, `MainStageProcessing.swift` | Selective source inspection, mapping and playback | Retain; separate ImportAdapters from runtime |
| `NordPiano.swift`, `NordNative.swift`, `NordBundle.swift` | Existing Nord pathway | Continue bounded adapters; decoding is not program/sonic equivalence |
| `SoundLibrary.swift`, `SetlistLibrary.swift`, `SessionSettings.swift` | Library metadata, recoverable sessions and settings | Retain format and recovery owners; later LibraryRepository interface |
| `SamplerInterchange.swift`, `LibraryBackup.swift`, `AssetDigest.swift`, `SetlistShare.swift` | Sampler bundles, pack manifests, hashes and shares | Reuse mechanisms after auditing semantics; do not rename old packs |

`Layer` already holds three audio effects, channel settings, plugin state and MainStage source records. `ExternalInstruments` constructs dedicated source-gain, compressor, filter and EQ nodes. Its observed ordering includes compressor before filter; the blueprint's filter-before-compressor order is a proposed behavior change requiring renders, migration and review, not an architectural cleanup.

`SetlistSchema` reads versions 1–4 and upgrades to 4; legacy layers/snapshot arrays are padded to fifteen. `TonicPatchState` has one sound plus root/timbre/gain/brightness/shimmer. Five independent tonic sources are new scope. Existing import reports and source archives must survive normalization.

## Dependency and ownership rules

Proposed dependencies (module names describe boundaries, not packages already extracted):

- InstrumentModel: Foundation-only versioned values, validation and capability identifiers.
- DSP: C processing and a stable ownership bridge; no library, cloud or UI dependencies.
- AudioRuntime: InstrumentModel + DSP + Apple audio/plugin adapters. Owns active, preparing and retiring graph generations.
- PerformanceCore: InstrumentModel + runtime command interface; note ownership, patches, snapshots, macros and tempo.
- ImportAdapters: InstrumentModel + LibraryRepository staging interface; source-specific inspection off the render thread.
- LibraryRepository: InstrumentModel + immutable asset store + transactional metadata. Retain current storage before considering SQLite.
- CloudInterface: LibraryRepository snapshots and asset transfer jobs; never in the playback dependency chain. Backup restore points and synchronization revisions are separate records.
- PlatformUI: PerformanceCore and library/import commands; macOS/iPadOS adapters keep their deployment constraints.

Data flow: source bytes → bounded preflight → adapter result and dependencies → staged validation → committed library revision → prepared runtime plan → admitted graph → UI acknowledgment. Runtime failure never rewrites the authored instrument. Missing plugins/assets produce an unavailable dependency report, not silence labeled as successful conversion.

Preparation performs file access, decoding, AU creation and allocation off render callbacks. Activation uses a bounded handoff at an audio boundary; old note owners retain their graph generation until release/tail policy completes. Control-side retirement drains resources after render acknowledgment. Cancellation/late completion cannot publish an obsolete generation. Tail resource caps and timeout behavior must be declared and tested; tails cannot grow without bound. No render-thread locks, network, disk I/O or unbounded allocations.

## Instrument and pipeline contract

The canonical proposal separates identity, source behavior, converted behavior and evidence. Stable UUID identifies an editable instrument; a separately computed canonical-content fingerprint identifies a revision. Asset SHA-256 identifies exact original bytes, not decoded audio similarity. Display names and private absolute paths never determine identity.

Target pipeline: range/velocity gate → transpose → zero or one MIDI effect → sampler/AU/external endpoint → sampler gain/envelope/filter → dedicated compressor → dedicated EQ → exactly three ordered optional audio FX → pan/fader → output group/master protection. External MIDI exposes downstream audio processing as unavailable unless audio is actually returned. Plugin internal processing remains opaque; do not claim bypass or gain matching without measurement.

Full model must represent zones, velocity curves/crossfades, tuning, frame-based loops, release/voice groups, controllers, envelopes, filters, modulation and macro ranges/inversion; processor definitions carry identifiers, versions, units, bypass and smoothing policy. Snapshot states reference stable instrument/layer IDs and parameter IDs. Unsupported source topology is preserved with findings, never truncated to three slots without a report. Source and converted behavior have separate revision identifiers.

The canonical-contract package now exposes public Foundation value types for zones/key and velocity crossfades, controller ranges, envelopes/filter, processor versions/units, slot-addressed macros, AU identity/state hashes, source/converted revisions, findings and required capabilities. The reviewed implementation reuses the existing `ukey-002-model-contract` work and fixes admission and resolution defects; see [the contract](UNIVERSAL-KEYS-MODEL.md).

Admission rejects unknown structured fields rather than dropping them, preserves optional opaque extension fragments and source bytes, refuses duplicate JSON keys/deep input, validates source hashes when recorded and computes a bounded sorted-key model fingerprint. `PlaybackContext` explicitly supplies verified assets, plugin states, installed exact plugin identities and supported engine/processor/capability identifiers. Missing dependencies never default to installed. An evidence URL is metadata, not reference-test verification.

This package is still outside the app targets. It is the executable data contract for downstream asset admission, migration, package transport and runtime integration; no existing imported sound is silently migrated or relabeled by this PR. No filesystem/audio rendering occurs here. `decodeValidated`/`encodedValidated` are admission APIs; bare Codable is not one. Processor schemas/units are independent StageKeys model choices, not vendor mappings or measured sonic parity.

| Adapter | Representation / required report |
| --- | --- |
| Audio/EXS/MainStage sampler | Native subset with exact source assets, mapping and omitted processing; verification scoped to evidence |
| MainStage unsupported synth/routing | Plugin/host required or unsupported; explicit authorized capture is a separate instrument |
| Ableton | New selective adapter; preserve collected asset identities, unsupported devices/macros/topology; no implementation claimed |
| Nord | Existing adapters contribute supported sample/program components; missing organ/synth/morph behavior remains essential omissions |
| AUv3/macOS AU | Plugin type/subtype/manufacturer, version, state blob hash, platform capabilities and parameter mappings; original plugin required |
| Capture | Captured status, note/velocity coverage, articulation, tails and frozen-control limitations; retain provenance |
| External MIDI | Destination capability and controller map; endpoint rebinding required on receiving device |

Statuses: native/verified, compatible approximation, captured, plugin required, external MIDI, unsupported. Findings record each supported/approximated/missing feature, reason, source location and evidence. A parsed file or finite render never upgrades fidelity status by itself. Rights default unknown/private; import success grants no sharing rights.

## Five-layer tonic contract

Introduce five stable tonic layer IDs, each with independent instrument reference, gain, key interval, pan, processing and enabled state. These are a separate runtime pool from the fifteen patch positions. Shared root/harmonic policy, fade and lock state are explicit. Changing key prepares replacement notes before fading old voices; sustain/note ownership and tail retirement use the runtime transaction system.

Migrate the legacy selected sound into tonic layer one, preserving all existing root, level, brightness, shimmer, enable and lock/recall semantics; other layers are empty and silent. Preserve legacy timbre/velocity-selector metadata even when not executable. Patch lock decides recall; snapshot lock decides snapshot application independently. Panic releases both pools without saving a changed session. Admission must budget twenty possible instruments plus retiring voices and plugins; physical device memory/CPU evidence determines actual supported limits.

## Migration and recovery plan

1. Record baseline commit, supported formats, tests and license notices. A release tag needs a deliberately selected qualified revision; none is created here. Preserve history and current product IDs.
2. Read existing schemas through their existing validated decoders. Preserve original session/library/archive bytes and exact imported assets with hashes in a separate recovery generation before translation. Never round-trip unknown legacy source fields through a narrower model.
3. Map layer UUIDs, fifteen slots, gains, ranges, transpose, processing order, snapshots, MIDI identities, plugin state, setlist ordering and source records explicitly. Normalize only declared fields; preserve unsupported state alongside findings.
4. Stage the new library in a sibling generation. Resolve all references and verify hashes before commit. Missing content remains an explicit unavailable entry; original source archives are distinct from playable representations.
5. Commit metadata and asset references through a recoverable generation pointer after durable writes. Crash before publication leaves the old generation authoritative. Restart validates the pointer and selected generation; failed imports cannot delete an existing asset.
6. Keep old application data readable by the previous build; no in-place downgrade or automatic overwrite of future schemas. Rollback selects the retained generation. GC waits until no live generation, backup or active runtime references an asset.

Required matrix: synthetic schemas 1–4 including short slot arrays; current setlist/library/settings; plugin state; missing/duplicate/renamed assets; source archives with unknown keys; tonic locks and snapshot ownership. Verify byte hashes, stable IDs, every mapped field, duplicate/reimport/restart/export, future-version refusal, corrupt metadata, low storage, interrupted writes and recovery retries. Existing `SessionSchemaVersionTests`, `SessionMigrationTests`, `SessionRecoveryTests`, `LibraryBackupTests`, `TransactionalImportTests`, `SetlistShareTests` and `TonicRecallAdmissionTests` are starting evidence, not proof of the proposed migration.

## Reviewable implementation backlog

Local issue drafts only; no GitHub writes or issue-state changes were made. Each row is one bounded PR candidate. Issue numbers below come from the supplied blueprint and need live verification before external tracker updates.

| ID / priority | Dependencies | Acceptance and existing work |
| --- | --- | --- |
| F01 P0 baseline | none | Inventory build/test baseline and source provenance; choose preservation tag after review; UKEY-001 |
| F02 P0 engine transactions | F01 | Failure injection for graph edits/startup/cancellation, stable note ownership and bounded tails; carry #123, #110, #55 |
| F03 P0 model contract | this review | Complete processor/zone/controller/plugin schemas, strict version/unknown-field policy and independent fixtures; UKEY-002 |
| F04 P0 asset admission | F03 | Stream hashes, bounded decode, safe staging, cancellation, no overwrite on failure; reuse AssetDigest and existing packs |
| F05 P0 migration adapter | F04 | Synthetic legacy matrix above, hash preservation, restart and rollback; carry #20 |
| F06 P0 ukpack transport | F04, F05 | Package gates in companion specification, clean-install round trip; carry #114 |
| F07 P0 processing adapter | F02, F03 | Saved-order compatibility, MIDI + compressor/EQ + three slots across sampler/AU; carry #112; UKEY-003 |
| F08 P0 tonic pool | F02, F05, F07 | Five sources separate from rack; locks, key changes, snapshots and bounded retirement; carry #16; UKEY-004 |
| F09 P0 performance UI | F05, F08 | Five visible strips/15 reachable, Perform/Edit/Library, undo/discard, macro and cue migration, accessibility; UKEY-009 |
| F10 P1 MainStage subset | F06, F07 | Supported mappings and omission report verified against authorized fixtures; UKEY-006 |
| F11 P1 Ableton subset | F06, F07 | Synthetic parser corpus, collected assets, explicit unsupported devices; capture assistant separately reviewed; UKEY-005 |
| F12 P1 Nord subset | F06, F07 | Per-format decoding/program evidence and missing-engine report; carry #215, #246, #247; UKEY-007 |
| F13 P1 private cloud | F06 | Separate sync revisions/restore points, conflicts, interrupted transfer and clean-device restore; carry #121; UKEY-008 |
| F14 P0 qualification | starts F02; Mac release after F09 | Mac hardware MIDI latency, 48 kHz/128 and 256 frames, eight-hour soak and supported memory budgets; physical iPad AUv3 is deferred; carry #4, #238; UKEY-010 |

First release scope: reliable offline sample/supported MainStage performance, processing, five-source tonic and local portable instruments. Expanded Ableton/Nord/cloud remain separately qualified capabilities. Signing, distribution and release actions require explicit requests. Licenses remain MIT for authored work with all scoped third-party notices retained; no vendor sounds or plugin binaries are added.

## Verification boundary

Run the independent proposal with `swift test --package-path Proposals/UniversalKeys --scratch-path /private/tmp/stagekeys-foundation-build`. Tests generate metadata only and do not use private content. Existing Xcode targets and release gates are unchanged. App builds, live audio, vendor fidelity, hardware latency, physical iPad and clean-device migration are separate checks and are not established by this prototype.

Initial prototype result (18 November 2026): the independent Swift package built and all five original XCTest cases passed, with zero failures and no private-fixture skips. Updated contract validation and additional regressions are documented in UNIVERSAL-KEYS-MODEL.md. Default cache locations were unwritable in the workspace sandbox; rerun used temporary compiler caches and disabled SwiftPM's nested sandbox as documented in the proposal README. This confirms only the listed model checks. No app release builds or hardware checks were run because no app target/source changed.
