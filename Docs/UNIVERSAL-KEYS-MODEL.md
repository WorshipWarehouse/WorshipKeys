# Canonical instrument contract — F03 / #12

18 November 2026. macOS-first executable metadata contract; app/runtime adoption remains downstream reviewed work. This PR preserves and completes the model work from `ef50de2`, independently of baseline PR #45. No legacy saved format, audio graph, vendor file or playable library is rewritten.

## Public package API and boundaries

`Proposals/UniversalKeys` exports public Foundation-only value types. A normal `import UniversalKeysModel` can construct values, admit a document with `Instrument.decodeValidated`, export with `encodedValidated`, compute `contentFingerprint` and resolve dependencies through `playability(in:)`. A test using an ordinary import verifies that this is not accessible only through `@testable`.

The package performs no disk/network access, media decoding, plugin instantiation, MIDI dispatch or audio rendering. Run admission/hash/encoding on the library/control executor, never a render callback. Runtime adapters must validate actual assets/plugins and cache an admitted revision rather than repeatedly hashing source documents in UI/render loops. This is not a `.ukpack` installer, a migration or a new synthesizer.

## Version, preservation and limits

- Version 1 is provisional. The version header is checked before interpreting the current payload shape. Future/old unsupported versions are refused. Malformed/oversized structure can be rejected before reading the version for resource safety.
- Structured fields use dynamic-key preflight. Enum `CodingKeys.allKeys` alone cannot detect unknown keys; the previous branch's check silently ignored them. Unknown structured fields now produce `unknownField` instead of being dropped on save.
- Duplicate JSON names, including equivalent escaped names, are refused at every object boundary. A structural scan bounds nesting to 64 and metadata to 16 MiB. Codable still validates syntax and types. No ambiguous duplicate `version` or nested effect key is admitted.
- Optional unknown information can be retained in `extensions` as raw JSON text strings (up to 64 fragments of 65,536 characters each). Valid fragments include JSON scalars. Whitespace/numeric spelling inside each fragment survives round trip. Unsupported mandatory behavior is represented separately by `requiredCapabilities`; opaque preservation is not executable support.
- `sourceDocument` retains exact bytes, independent from normalization. If source hash and bytes are both recorded, SHA-256 must match. An absent hash or bytes remains unverified; it is not inferred from parsing. The bounded encoder also rejects documents that would exceed 16 MiB after base64 encoding.
- Existing bare `Codable` APIs remain serialization primitives, not whole-document admission APIs. Use `decodeValidated` and `encodedValidated` at library/package boundaries. All values are mutable for editing, so validate again before publication.

UUID is editable identity. `sourceRevision` identifies the source behavior record, `convertedRevision` identifies a converter revision; neither overwrites the other. The model revision fingerprint is SHA-256 of validated UTF-8 JSON encoded with sorted keys and unescaped slashes by Foundation JSONEncoder. It includes identity and opaque source/extension content. It excludes no fields and makes no cross-format equivalence claim. This is a model encoding definition, not RFC 8785 or a ZIP/manifest fingerprint. Changing producer encoding rules requires a schema/fingerprint revision; transport must explicitly declare its own encoding contract.

## Typed instrument data

| Data | Contract |
| --- | --- |
| Assets | Lowercase SHA-256, positive byte count, exact `samples/<hash>.wav` path; unique identities; actual byte/hash/audio/frame checks are performed by asset admission |
| Zones | Root/key range 0–127; velocity 1–127; independent key/velocity crossfade widths; velocity curve; tuning; voice/release groups; half-open sample and loop frame ranges |
| Controllers | Sustain and aftertouch enable; CC1/expression normalized ranges; pitch-bend range/inversion |
| Shaping | Millisecond ADSR envelope, normalized sustain, declared filter range/resonance |
| Pipeline | Transpose then optional one MIDI processor, dedicated compressor, dedicated EQ, exactly three optional audio processors; preserves metadata, not automatic legacy graph reordering |
| Processor | Algorithm ID, revision, bypass, smoothing, finite parameters and unit metadata; known families enforce ranges and reject unknown parameter spellings |
| Macro | Independent min/max/inversion; processor family plus optional stable slot (`midi`, `compressor`, `eq`, `fx1`–`fx3`); an omitted slot is allowed only when the family resolves uniquely |
| AU identity | Platform kind (`macAU`/`auv3`), four-byte component type/manufacturer/subtype, exact version, optional state SHA-256 and capability requirements; display names are not identities |
| Findings | Feature, supported/approximated/captured/missing/unsupported/required dependency disposition, explanation and optional evidence reference |

Known parameter units are `dB`, `ms`, `Hz`, `Q`, `ratio`, `octaves` and `normalized`. Optional unit metadata must match the known definition when supplied. Unknown processors can be preserved with finite parameters but are unavailable until a runtime explicitly reports support for the exact `(identifier, version)` pair. Bounds and algorithms are independently designed declarations, not vendor-family fidelity evidence. Additional routing, synth modulation and unsupported source topology stay in source archives/extensions/findings until a reviewed schema and engine can execute them.

Macro resolution rejects absent/ambiguous slots, absent parameters and known endpoints outside their parameter range. It never sends one macro blindly to two identical chorus families. Compression and EQ dedicated slots reject MIDI/wrong-family definitions. None of these guards constitute a DSP implementation.

## Explicit playback dependency resolution

`PlaybackContext` defaults to **no verified assets, plugins, engines, processors or capabilities**, and no available external MIDI endpoint. The caller supplies these facts after actual local checks. Resolution is pure model logic and does not itself verify a disk file, host or permission.

- Invalid documents and missing/unsupported feature findings return `unplayable`.
- Missing required capability IDs or active processor revisions return `requiresCapabilities`.
- Missing declared samples/plugin state hashes return `requiresAssets`.
- A plugin instrument requires its exact typed identity/version; success returns `playablePlugin`, never `playableNative`.
- External MIDI needs an available destination and returns `playableExternalMIDI`, never a claim of native sound portability.
- Native sample/synth instruments require a supported engine. A sampler also needs a zone map and verified dependencies. Synth declarations need an explicit native engine ID; there is no invented generic synth fallback.
- A required uncaptured source behavior remains `requiresCapture`; plugin dependency findings do not disappear merely because sample zones were parsed.

No active downstream audio processing is accepted on a MIDI-only instrument, because no returned audio exists to process. Missing capture requirements remain unavailable for every instrument family.

`nativeVerified` requires supported feature findings and evidence references but is still a declaration requiring independent evidence review. A URL is not measured fidelity. Presence in the model, `.approximation`, a valid hash, or a finite test render never upgrades sonic/format compatibility or redistribution permissions. Rights remain unknown/private/permitted metadata, not an export authorization.

## Verification and review

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/ukeys-model-clang \
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/ukeys-model-swift \
swift test --disable-sandbox --manifest-cache none \
  --package-path Proposals/UniversalKeys \
  --scratch-path /private/tmp/ukeys-model-tests
```

The existing branch originally ran 13 tests with two failures: top-level unknown-field refusal and invalid macro-target refusal. Updated tests exercise admission at nested boundaries; duplicate/escaped JSON names; depth/size/extreme ranges; known SHA-256 vectors; exact opaque source/extension retention; macro ambiguity/bounds; known parameter units; missing assets/engines; unknown capabilities/processor revisions; exact AU identity/state; source/converted revisions; invalid fingerprints; and public consumer access. Final local result: **28 tests passed, zero failures and zero skips** on macOS 27.2 / Xcode 27.2. Source and model fingerprints are also checked against the independent system CryptoKit SHA-256 implementation across multi-block binary data. Tests use only generated metadata, with no private fixture requirement. The new `model-contract` GitHub Actions job executes this package for model/CI changes; existing app Release jobs remain unchanged.

This is contract coverage, not app playback, transport security, vendor conversion, sound quality or physical iPad qualification. Downstream unmerged asset/transport/tonic/UI branches must rebase onto the reviewed contract and migrate the old optimistic `playability(pluginInstalled:capturedAssetsPresent:)` API to explicit `PlaybackContext`. They are not silently merged or counted as implemented app features.
