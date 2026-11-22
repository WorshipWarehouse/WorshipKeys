# Ableton pack inventory and exact member extraction

`AbletonPack` is a backend foundation, not yet an ALP import screen. It reads the
observed gzip/pl-a container into a new caller-owned staging directory. It keeps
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
permit renaming compressed bytes to AIFF or claiming playable conversion. Verified native decode is implemented separately as described below. Safe reference
layout, original-pack linkage to
the saved report, catalog transaction ownership and app selection UI remain work.
Contained presets are alternatives; the app must not automatically layer them all.

## Verification

`AbletonPackTests` creates original archives/audio and checks gzip limits, stable
identities/hashes, ignored records, exact aliases, ambiguous names, unsafe/overflow
bounds, invalid signatures, partial overlaps, source/extraction cancellation,
existing files/directories, symlink outputs, changed spool payloads and cleanup.
It extracts a generated preset and WAV, then plays that instrument through the
existing actual sampler engine. The signature-only FLAC fixture tests metadata
admission only; it is never treated as decoded or playable audio.

Three final native regressions pass: AbletonPackTests, AbletonLiveSetTests and
AbletonReviewImportTests. The pack regression also passes with AddressSanitizer
on the Swift core and C objects. The final unsigned universal macOS artifact
passes. The Swift-owned input/output byte pointers stay inside nested unsafe-buffer
closures and are cleared before return/yield; zlib state is disposed on the control
actor. No render callback or C DSP implementation changed. System zlib/framework
internals are not themselves sanitizer-instrumented by this run.

The native reader staged the owner's authorized local pack outside the repository:
13 presets, one set and119 audio members;133 recognized members, no member issues
or ambiguous names. This verifies container inventory/hashes, not preset semantics
or FLAC playback. The original source hash matched the earlier independent probe.
No vendor archive, preset or audio payload is checked into this repository.

Private metadata observations show neutral full-range sample selectors and loop
modes/crossfades that require further adapter work. Those values are not silently
flattened or declared reproduced. See ABLETON-PACKS-VALIDATION.json for fresh input
hashes and checks. Prior full-suite results precede this backend change; no new full
suite or complete pack-to-performance workflow is claimed here.


## Derived audio precision

`AbletonPackAudio` uses Apple's native decoder to produce actual float PCM AIFF,
WAV or CAF. It checks the first FLAC STREAMINFO block, bounds decoded size before
allocation, verifies rate/channels/frame count, checks integer precision and the
source PCM MD5 when present, then rereads the derivative and compares a canonical
hash of every sample. Raw source and derivative SHA-256 hashes are retained in its
artifact record. Output publication is exclusive and atomic; failed/cancelled
operations remove only their own temporary directory. Original FLAC bytes remain
unchanged. Inputs above 24-bit precision, more than two channels, unknown frame
counts or unsupported rates are refused. This helper is not yet connected to the
app's pack workflow. The metadata layout/checksum follows RFC 9639 sections 8.2
and 9.5; decoder execution and source-app sound behavior are separate questions.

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
checks those three codec paths, not all119 samples or original-app DSP behavior.
See `ABLETON-PACK-AUDIO-VALIDATION.json` for source hashes and fresh results.
