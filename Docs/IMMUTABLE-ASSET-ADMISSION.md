# Immutable self-contained asset admission

Refs #17. This is the runtime staging adapter for existing self-contained sound
imports, based on merged main `02d4087`. It does not adopt the proposal model into
the app, implement ZIP transport, or migrate legacy sampler/source archives.

## Storage and publication

`AssetDigest.Identity` pairs a streamed SHA-256 with actual byte count. Strict
admission opens ordinary files with `O_NOFOLLOW`/`O_NONBLOCK`, rejects nonregular
inputs, counts the reads, checks source size/change timestamps, and independently
re-reads the written candidate. A supplied length/hash declaration must match;
file attributes and declarations cannot override the counted bytes. Legacy
`sha256(URL)` callers retain their existing behavior.

`LibraryAssetStaging` owns a nonblocking, per-managed-folder lock and a private
same-volume staging directory. Audio candidates are fully read as float PCM in
4096-frame blocks; empty, unreadable, truncated-at-read and non-finite audio is
rejected before publication. Byte buffers are at most 1 MiB, and the audio reader
admits at most 64 channels. Apple sampler validation also precedes publication;
sound banks first receive a bounded RIFF length/chunk/list preflight, then use
Apple's bank loader rather than pretending to be decoded PCM. This preflight is
not a complete SoundFont/DLS semantic validator or native-loader crash isolation.
Its independent framing checks use the public [SoundFont 2.04 specification](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf), sections 3–4.
The malformed-bank regression exposed a native loader trap for non-bank bytes;
that case is now rejected before calling the native loader. Structurally plausible
malformed-bank fuzzing and native validation isolation remain qualification work.

New objects use `<sha256>.<extension>` under the existing managed sound folder.
Publication hard-links a fully staged candidate without overwriting a destination,
re-verifies the installed bytes, sets owner-read-only permissions and syncs the directory.
Deduplication re-reads installed bytes and actual length; a matching filename or
catalog hash alone is insufficient. A damaged existing object is refused and left
untouched for repair. Original source bytes are copied without rewriting.

Only new objects belong to the transaction's rollback set. Reused committed bytes
are never deleted on failure. A per-file admission checkpoint removes rejected
candidates while preserving earlier valid preparations. Storage failures and
cancellation abort the whole batch. Valid-file/invalid-format mixed selections
retain the existing per-file outcome behavior.

All admitted objects are verified again before the existing atomic catalog write.
The catalog's optimistic compare-and-write still refuses concurrent edits. The
asset transaction acknowledges commitment immediately after that write, before
any fallible UI refresh; a refresh failure cannot delete committed sound bytes.

## Runtime integration and ownership

Existing direct rack import and single catalog import use the adapter. Bulk import
prepares/copies, reads audio, verifies dedup targets, publishes and performs final
hash checks on workers using immutable requests/receipts. Mutable transaction and
observable catalog state stay with the coordinator. Cancellation has a small
thread-safe token shared with workers; no mutable Store state crosses that boundary.
Apple sampler instantiation/validation stays on main. Direct synchronous single-file
APIs remain synchronous, including their byte checks and native calls; this is not
a claim that all import UI work is nonblocking or performance-qualified.

A worker that fails before returning a publication receipt removes its own new
object. If cancellation arrives after publication but before coordinator adoption,
the receipt is recorded as owned before rejection, so rollback still removes it.
Receipts bind to their staging transaction, so a stale coordinator cannot adopt
or delete another transaction's new object in the same managed folder.
The transaction lock remains held until commitment/rollback. The retained lock file
is not unlinked, which prevents separate lock domains between processes.

No render callback, DSP, audio graph, startup or MIDI behavior changes. No saved
schema is rewritten and no factory/vendor content is added. The committed Xcode
project and test-core source list include the new adapter for both app targets.

## Automated evidence

Synthetic extensions to existing default-gate programs cover:

- Known SHA-256 and multi-chunk actual length; independent copy re-read; exact
  original bytes; false hash/length declarations and a source changed mid-read.
- Missing files, symlinks, directories, FIFO inputs, malformed/non-finite audio,
  malformed RIFF bank containers,
  NUL paths, linked managed roots/lock files, unsafe identifiers and external
  candidate paths.
- Verified deduplication, read-only objects, refused concurrent admission and
  refusal to overwrite corrupt installed bytes.
- Injected ENOSPC/EIO during copy, before/after publication and before catalog
  commitment; cancellation during copy, after publication, at commit and between
  worker publication/adoption. Prior catalog bytes and installed asset identity
  remain unchanged after those failures.
- Actual Store batch rollback after a second-file storage failure, duplicate
  health checks, single-import new/reused-object commit refusal, cancellation,
  retry, restart and the existing
  portable-library regressions.

The first implementation misclassified an injected second-file ENOSPC as a
per-file failure, committing an earlier preparation. The regression reproduced
“Disk-full after an admitted file must preserve the entire current catalog”.
Storage faults now abort the transaction rather than becoming mixed-file outcomes.

## Local verification — 19 November 2026

The complete default library gate passed: **143 passed, 12 explicit private-fixture
skips, zero failures** (145 Swift + 10 C programs). After the final receipt binding
change, `TransactionalImportTests` and `LibraryBulkImportTests` passed again.
Exact final unsigned universal macOS and simulator artifact gates passed, including
content/license/document metadata and simulator icon checks. Runner safety (7),
foundation verifier safety (5), library-gate coverage, source-distribution safety
and whitespace checks passed. Private fixtures were not exercised.

## Scope and remaining qualification

This adapter covers the existing WAV/AIFF/AIF/CAF/SF2/DLS self-contained path. Old
UUID-named objects and readable formats stay intact; there is no bulk migration,
asset garbage collection or change to EXS/preset/Nord conversion. Those paths keep
their existing provenance and limitations. A filename extension is not a new
canonical codec declaration or a portability/fidelity claim.

Managed folders and picker URLs are app/user-owned filesystem inputs, not an
untrusted archive extraction API. ZIP path/collision/bomb limits, source-blob rights,
portable package dependency admission and durable multi-file library generations
belong to their subsequent roadmap issues. A crash after object publication may
leave an unreferenced verified object/private staging directory; the current
catalog remains authoritative. Automatic orphan cleanup is not introduced because
saved patches or other retained generations may still reference old assets.

Failure injection runs on a healthy local filesystem; it is not physical disk-full,
power-loss, corrupted-volume or long live-performance qualification. Physical iPad
is deferred; simulator checks guard shared code only. Hosted CI remains denied by
account billing and the owner elected to wait to merge. Keep its checks intact.
