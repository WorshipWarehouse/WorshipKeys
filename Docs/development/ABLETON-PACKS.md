# Selective Ableton pack import

Import Sounds → Ableton accepts `.alp`. Choose one contained preset or set,
review its independent sources, then create a patch with 1–15 selected instruments.
Alternatives are never automatically layered. `AbletonPack` reads the observed
gzip/pl-a container into a new caller-owned staging directory. It keeps
the original compressed bytes, a derived spool, and a versioned inventory with
source/spool/member hashes, original names, offsets, sizes, types and issue records.
Unknown index records remain in the unchanged original; they are not claimed as
fully decoded metadata.

Staging streams input/output and rejects corrupt, truncated, trailing or concatenated
gzip. Limits are 2 GB compressed, 8 GB expanded, 32 MB index, 2 GB per member and
20,000 scanned records. Payload bounds and signatures are checked before hashing.
Partial overlaps are refused. Exact range aliases share verification work, bounded
by spool size rather than reference count. Unsupported signatures, unsafe names
and invalid member bounds remain visible as nonextractable records, so otherwise
usable members remain available for explicit selection. This is an observed
container reader, not qualification of all ALP revisions or content types.

Extraction chooses an admitted member ID and writes only to an exclusive caller-
owned destination. It copies exact bytes without changing a codec or extension,
checks the member hash, refuses existing files/symlinks, and removes only its newly
created partial output on failure/cancellation. Staging uses atomic exclusive
`mkdir`; an existing directory and its contents are never cleanup targets.

The inventory returns audio correspondence candidates, not a first filename
match. Case/Unicode-equivalent names remain ambiguous. An `.aif.flac` member can
suggest an `.aif` reference, but its payload is still FLAC. That hint does not
permit renaming compressed bytes to AIFF. The selection path extracts original
FLAC and creates verified float PCM CAF derivatives for sampler preparation.
Source reference paths are not used as output paths: unique name matches map to
owned files identified by member IDs. Missing or ambiguous names remain explicit
issues. Case/Unicode-equivalent aliases are not resolved by picking the first.

Selection bounds audio extraction plus derivatives to 4 GB. Shared payloads are
prepared once per selection. The retained archive contains `source.alp`, the exact
selected `source.adg` or `source.als`, and `pack-manifest.json`. The manifest records
parent/member identities, source reference paths, resolved member/audio hashes,
codec artifacts and unresolved references. Original bytes of other members remain
inside the complete pack. The saved deconstruction report hashes all three archive
files; assembly streams and verifies them before creating a performance. Parent
pack/member identity salts source IDs, preventing reuse from identical preset XML
with different pack dependencies. Saved library edits are reused only under that
identity and a verified archive. Managed assets/archive/catalog preparation uses
the existing import transaction; cancellation or catalog refusal removes only
newly owned files. Preview staging can be discarded explicitly. Crash-orphan
staging collection remains separate work.

## Verification

`AbletonPackTests` creates original archives/audio and checks gzip limits, stable
identities/hashes, ignored records, exact aliases, ambiguous names, unsafe/overflow
bounds, invalid signatures, partial overlaps, source/extraction cancellation,
existing files/directories, symlink outputs, changed spool payloads and cleanup.
It extracts a generated preset and WAV, then plays that instrument through the
existing actual sampler engine. The signature-only FLAC fixture tests metadata
admission only; it is never treated as decoded or playable audio.

The initial backend validation recorded three passing native regressions: AbletonPackTests, AbletonLiveSetTests and
AbletonReviewImportTests. The pack regression also passes with AddressSanitizer
on the Swift core and C objects. The final unsigned universal macOS artifact
passes. The Swift-owned input/output byte pointers stay inside nested unsafe-buffer
closures and are cleared before return/yield; zlib state is disposed on the control
actor. No render callback or C DSP implementation changed. System zlib/framework
internals are not themselves sanitizer-instrumented by this run.

The native reader staged the owner's authorized local pack outside the repository:
13 presets, one set and 119 audio members;133 recognized members, no member issues
or ambiguous names. This verifies container inventory/hashes, not preset semantics
or FLAC playback. The original source hash matched the earlier independent probe.
No vendor archive, preset or audio payload is checked into this repository.

`AbletonPackWorkflowTests` exercises explicit alternative selection, independent
split-strip audio, internal sampler definitions, missing and ambiguous sources,
parent-sensitive identity, duplicate asset/archive reuse, retained-file tampering,
save/reopen, independent gain, selection and parent-copy cancellation, preservation
of existing destinations, catalog-lock rollback and genuine embedded FLAC through
sampler preparation. Historical backend and codec records are
ABLETON-PACKS-VALIDATION.json and ABLETON-PACK-AUDIO-VALIDATION.json; their scope
statements describe those earlier checkpoints. They are not complete ALP version,
source DSP or sound-library qualification.


## Derived audio precision

`AbletonPackAudio` uses Apple's native decoder to produce actual float PCM AIFF,
WAV or CAF. It checks the first FLAC STREAMINFO block, bounds decoded size before
allocation, verifies rate/channels/frame count, checks integer precision and the
source PCM MD5 when present, then rereads the derivative and compares a canonical
hash of every sample. Raw source and derivative SHA-256 hashes are retained in its
artifact record. Output publication is exclusive and atomic; failed/cancelled
operations remove only their own temporary directory. Original FLAC bytes remain
unchanged. Inputs above 24-bit precision, more than two channels, unknown frame
counts or unsupported rates are refused. The pack workflow uses CAF derivatives internally.
The metadata layout/checksum follows [RFC 9639](https://www.rfc-editor.org/rfc/rfc9639.html)
sections 8.2 and 9.5; decoder execution and source-app sound behavior are separate questions.

Generated genuine 16-bit stereo and 24-bit mono FLAC fixtures exercise all three
containers, compare every expected sample and play a derived instrument through
the native sampler. The test also covers mismatched hashes/checksums, truncation,
size budgets, cancellation, existing/symlink destinations and temporary cleanup.
A native FLAC read at the exact end of the file returned eofErr; reads now stop at
the independently checked declared frame count instead of requesting another block.

Complete full-range sample SelectorRange values (0,127,0,127) are treated as
neutral. Other or incomplete selectors remain unsupported. The bounded sampler
adapter accepts explicit loop mode 0 as no-loop in addition to its legacy mode 3
no-loop fallback; mode 1 remains forward looping. Nonzero loop crossfades remain
unsupported. These are independent adapter conventions, not a measured equivalence
claim for Ableton's sampler response or effects.


The three focused codec/pack/sampler regressions and the codec AddressSanitizer
run pass. The unsigned universal macOS release artifact passes. A private local
probe decoded the first, middle and last audio members of the authorized pack to
AIFF and verified their supplied PCM checksums and reread sample hashes. This
checks those three codec paths, not all 119 samples or original-app DSP behavior.
See `ABLETON-PACK-AUDIO-VALIDATION.json` for source hashes and fresh results.


## Reviewed workflow validation

Five affected native regressions pass, including the new workflow and codec tests.
The workflow also passes AddressSanitizer, and the unsigned universal Mac artifact
passes with the new selection card. An authorized private preset was selected,
prepared, retained, reviewed and assembled through Store. Its 11 FLAC references
resolved and decoded; a note inside its saved key/velocity ranges produced finite
nonzero audio through the actual sampler. All three retained archive files verified.
The first probe velocity was outside the source's 1–96 range and correctly remained
silent; retesting at MIDI64 required no change to source mapping. This verifies one
preset's bounded playback path, not source-app DSP or every preset in the pack.
No vendor payload is committed. See ABLETON-PACK-WORKFLOW-VALIDATION.json for exact
inputs, test outcomes, aggregate private-source evidence and remaining limits.


The complete default suite on workflow code commit0183c61 reports156 passed,
12 private-fixture skips and0 failures. IMPORTERS-FULL-VALIDATION.json records the
fresh outcomes and input hashes. The isolated generated native Mac walkthrough
confirmed both alternative preset choices, an initially disabled review action,
explicit selection, intended strip numbers, missing-source visibility and separate
performance controls after creation. The rendered import sheet scrolls to its
create action. Saved strip names/ranges matched the observed screen. See
ABLETON-PACK-UI-VALIDATION.json; this is a Mac pointer/keyboard walkthrough, not
physical iPad or complete accessibility qualification.
