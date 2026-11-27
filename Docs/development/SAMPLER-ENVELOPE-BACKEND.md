# Sampler envelope backend checkpoint

The optional derived-envelope load path preserves the original preset and sample
bytes, bank-relative envelope differences, unrelated envelopes and sample zones.
Unsupported mappings and out-of-range results are rejected rather than clipped.
With no override, the existing load path is unchanged.

This historical checkpoint is backend groundwork. Per-strip persistence, editor controls and controller
integration are not implemented in this checkpoint. It does not establish source
application sonic equivalence.

The subsequent integration is documented in [Imported sampler envelope editing](SAMPLER-ENVELOPE-EDITING.md).

## Local validation — 26 November 2026

- SamplerEnvelopeEditTests: passed
- SamplerAttackTests: passed
- EXSEnvelopeTests: passed
- NativeBankRestorationTests: passed

These generated-fixture checks include real native sampler attack/release renders,
source byte/hash preservation and native bank restoration. The initial test
compile failed on a throwing assertion; a subsequent fixture lookup failed on
numeric bridging. Both test issues were corrected before the four checks passed
against the unchanged compiled core. No hardware qualification is claimed.
