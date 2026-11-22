# Local architecture notes

The ownership map remains [UNIVERSAL-KEYS-FOUNDATION](../UNIVERSAL-KEYS-FOUNDATION.md).
Retain the existing SwiftUI → PerformanceStore → AudioController/rack → Swift/C
DSP path. Do not modify the legacy StageKeys repository.

LOCAL-001 adds PerformanceDeconstruction in MainStagePatch.swift as the import
boundary: a performance has source components and reusable definitions; each
instrument source optionally maps to one live Layer UUID. Existing ExternalSound,
NativeSamplerProgram and ImportedRack own instruments, sample groups/zones and
processing. They are reused, not replaced by another sampler model. A source
archive ID and file hashes retain exact source provenance. Missing/unsupported
sources receive silent empty layers and visible reports, never substitute audio.
Identified shared buses stay scoped to the archive/report because this slice does
not implement their routing. Source groups/velocity zones never allocate strips.

Definitions deduplicate metadata by canonical encoded ExternalSound hash. Audio
assets are referenced through the existing managed library, not copied per strip.
Prepared plans use stable source IDs and live-layer UUIDs. Commit refuses a plan
if the library/source metadata changed since review. Patch duplicates remap live
links; the original report remains historical when a sound is replaced.

All parsing/validation/serialization happens on existing import/control paths.
No render callback, C ABI, audio graph topology or DSP changes were introduced.
The existing exact-byte session recovery migrates schemas 1–4 to schema 5; older
builds refuse schema 5 rather than silently discarding the new source report.
