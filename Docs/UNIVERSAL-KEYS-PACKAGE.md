# Provisional .ukpack specification, version 1

Review draft, 18 November 2026. Companion to [foundation architecture](UNIVERSAL-KEYS-FOUNDATION.md). No installer/exporter or file association is implemented. Existing `.stagekeyspack` and `.stagekeyssetlist` remain distinct formats.

ZIP container layout:

```
manifest.json
instruments/<uuid>.json
samples/<sha256>.wav
patches/<uuid>.json
effects/<uuid>.json
source/provenance.json
compatibility/report.json
```

Manifest fields: `format: "universal-keys-package"`, `version: 1`, package UUID, revision fingerprint, minimum reader capabilities, instrument/patch entry IDs and a file table. Each file table entry has a normalized relative path, exact byte length, lowercase SHA-256, media type and role. Hashes cover exact uncompressed bytes. Manifest is excluded from its own file table and fingerprint input; package-level revision encoding remains a transport decision. The model-level fingerprint is defined in UNIVERSAL-KEYS-MODEL.md and must not be confused with ZIP/container identity. ZIP timestamps/order do not determine identity. Asset extensions represent actual content; future CAF/AIFF support needs explicit codec identifiers, not renamed bytes. The prototype currently permits WAV references only.

Instrument schema proposal: see `Proposals/UniversalKeys/Sources/UniversalKeysModel/Instrument.swift` and [the canonical model contract](UNIVERSAL-KEYS-MODEL.md) for implemented metadata admission, source preservation and explicit capability resolution. Transport remains separate roadmap work. Source document bytes are optional local-only provenance in the prototype. A distributable package must externalize authorized source blobs by hash and exclude them by default, including opaque source/plugin state capable of embedding private content. Compatibility report references source and converted revisions, essential dependencies, feature findings and evidence. It must distinguish playable, approximate, captured, plugin-required, external MIDI and unsupported outcomes.

Import is a transaction:

1. Read bounded manifest and inspect version/capabilities before payload decoding. Unknown major versions are refused with source untouched. Reject unknown mandatory capabilities; retain unknown extension payloads byte-for-byte, or refuse an edit/export that would discard them.
2. Enumerate ZIP central/local records consistently. Refuse duplicate or case/Unicode-colliding paths, absolute/drive paths, backslashes, dot components, NUL, symlinks, hard links, encrypted entries and special files. Extract only listed regular files into a new private staging root; never follow links or resolve dependencies outside it.
3. Initial proposed policy: 16 MiB JSON, 10,000 entries, 4 GiB per asset, 32 GiB total expanded bytes, 200:1 maximum expansion ratio. Enforce streaming counters independently of archive headers and available disk capacity. These limits need device qualification and UI reporting; the prototype only enforces its 16 MiB JSON admission limit.
4. Check exact file lengths/hashes, actual audio decodability, frame bounds, zones, loops, processor versions, plugin availability and every referenced dependency. A syntactically valid manifest is not a playable instrument. Quotas and cancellation leave the old library unchanged.
5. Show compatibility, missing dependencies and rights summary before install. Never substitute an unsupported essential engine silently. Sharing eligibility is explicit per asset/source, defaults unknown, and requires an applicable permission record; a string flag alone is not authorization.
6. Publish a validated generation atomically, then acknowledge install. Deduplicate only by verified bytes. Failed imports remove only their staging files. Preserve recovery generations and original source bytes where required.

Export uses a stable library revision and fresh destination; validate before publishing. Include only selected dependencies with permitted use and explicit export scope. Opaque plugin presets do not make plugins portable. Personal backups and public/share exports need distinct policies. Public recipes can name dependencies without embedding restricted sounds. Diagnostics use package-relative IDs and redact private paths.

Required transport tests: round trip to a clean library and different root with identical asset hashes; duplicate/reimport/restart; future version and unknown mandatory capability; missing plugin/assets; forged hashes/lengths; invalid loops; malformed audio; ZIP traversal/link/collision/bomb; disk-full/cancel/crash at every publication boundary; private source excluded on share. These are future acceptance criteria, not passing checks in this change.
