# Reviewed Nord shared graph — 27 November 2026

This checkpoint connects selected, source-backed native effect proposals to the
shared graph backend. It is an explicit partial native reconstruction, not Nord
sound equivalence. The complete deconstruction goal remains active.

## Review and provenance

PerformanceDeconstruction report version 5 adds SharedGraphBinding: source bus IDs,
ordered selected source component IDs, native stage UUIDs, source→bus input levels,
original per-strip routes and an approximation acknowledgement. Original source
components, raw parameters, scope, classification, source topology and source
files are unchanged. The binding is a separate reviewed choice. Session schema 13
prevents older software from silently accepting the new report semantics.

This adapter is restricted to the decoded Nord Stage 4/OpenNord contract with
explicit upstream relationships. Each chosen bus needs at least one supported
native processor proposal; unsupported compressor amount/response is not turned
into invented threshold/ratio/time controls. Selected processors retain source
order and saved enabled state. Native unity links are created only between selected
buses with an actual decoded relationship. Selected upstream buses have no direct
main return while their selected downstream stage returns to main. Unselected
paths and processors are omitted with explicit acknowledgement and retained in
the report. No shortcut link bypasses an unselected source bus.

Inputs must be resolved, internal instrument sources with known direct relationships
to their chosen bus. Existing hall sends cannot be combined implicitly. The two
review mechanisms are mutually exclusive. Selected input strips use send-only
routing; removal restores the exact previous optional route. Compare-and-swap
checks refuse removal/assembly if prepared routing changed after review. Replacement
and strip-effect selection are gated while a shared review is attached. Import
rebuilds the raw Nord preview from the current library, removes the reversible
review for comparison, and refuses stale replacement data before activation.

## Assembly and saved changes

The common Plan.assemble creates one independent strip per selected instrument,
new destination layer IDs and a native shared graph derived from the binding.
Omitted input sends do not become voices or fallback audio; all original input
provenance remains in the report. Stage and layer IDs are remapped in local patch
duplication. Local library save/reopen retains both graph and binding. The existing
portable-sharing refusal for local source-archive reports remains unchanged;
this feature does not authorize redistributing source archives or sample assets.

Import UI exposes available bus proposals, explicit input toggles/native levels
and acknowledgement of native approximations, skipped processors, unity links
and terminal main returns. The saved report shows source→native stage mappings,
selected component order and original input routes. It compares the expected
import graph with current native data; changes/removal are reported rather than
claiming that the original import record is the current runtime state. Original
source scope and decoder detail remain labeled separately from reviewed mappings.

## Evidence and remaining work

ReviewedNordSharedGraphTests generates an original decoded envelope and native
PCM replacements. It checks unsupported/unknown choices, missing acknowledgement,
CAS refusal, partial selection, changed-library rejection, exact raw/envelope
bytes, separate organ-chain/rotary paths, shared processor scope, unresolved silence,
actual native audio, direct rotary-input independence, current-versus-original
graph comparison, duplicate/local-library identities, reorder, schema admission
and restart. A first test attempt requested a portable source report and correctly
hit the existing localSourceReport refusal; the corrected test explicitly verifies
that policy rather than expanding it. Final build/regression/UI outcomes are in
REVIEWED-NORD-SHARED-GRAPH-VALIDATION.json.

Reusable strip presets with shared graph dependencies, further source-specific
processor/master translations and the complete end-to-end source acceptance audit
remain work. Hardware latency, live-rig soak, physical iPad and source sonic
matching remain unverified. No proprietary Nord assets or implementation are
bundled; the external OpenNord decoder/license boundary remains unchanged.
