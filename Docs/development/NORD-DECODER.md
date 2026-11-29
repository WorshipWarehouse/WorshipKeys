# Optional local Nord program decoder

The application consumes a data envelope (`.uwknord`) produced using a separately
installed WorshipWarehouse OpenNord checkout. It does not contain an additional
Nord binary parser or any OpenNord runtime code/tables. The current adapter is
uses the fork's Stage 4 program and organ, piano and synth preset readers. Other Nord models, Live-slot variations and direct bundle-program conversion remain outside this adapter.

Prepare a report locally (no download, install, network or upload is performed):

```sh
python3 Tools/decode-nord-program.py --opennord /path/to/opennord \
  /path/to/Program.ns4p /path/to/NewProgram.uwknord
```

The selected checkout must be clean, have its dependencies already installed, and
expose `ns4Codec.decode`, `decodeAllParams` and `buildParamMap`. Only use a trusted
checkout: this developer tool executes its decoder through esbuild and Node.
The recovery check on 22 November 2026 tested fork revision
`67386a5cc37dd6cb9fc43cf146b303ef05c568cd`, using a separate local esbuild
0.25.5 installation. The earlier development record used
`a4ee7d847fefcb93361f6dae56025e11da41adf6`.

Open **Import Sounds → Nord** and select one or more programs, presets, sample
files or bundles. The Mac launcher can set `WORSHIP_KEYS_NORD_DECODER` to the
absolute path of a trusted local executable. It takes a staged input and a new
output path. A local wrapper can run the command above. Program reports are
verified against the selected bytes. Distinct Scene I and II layer activations
become separate patches, sharing a single retained source. Bundle dependencies
are converted before the enclosed programs.

The local bridge can identify exact filenames in OpenNord's public Nord catalog.
The app first checks the library and neighboring files. It can retrieve an exact
catalog match directly from Nord, convert the file locally, and link its
instrument where the decoded settings support playback. Failed downloads,
missing engines and unsupported processing remain visible in the import report.

The same executable can convert `.nsmp`, `.nsmp3` and `.nsmp4` inputs. It writes a
JSON manifest and WAV strokes into the per-import destination. Worship Keys
validates the source hash, audio format, dimensions, and key/velocity ranges
before saving a native sampler. Forward loop markers and relative stroke levels
are preserved. Per-note voicing, loop decay and hardware synthesis controls stay
with the original file.

## Source and licensing boundary

The inspected fork's package declares `AGPL-3.0-or-later`; its license remains in
that checkout. The tool builds a temporary local executable containing that code,
uses it once, then deletes it. Neither that executable nor the fork's source,
firmware-derived tables, presets or audio is checked into or bundled with this
MIT application. The authored bridge and data consumer do not change the app's
existing license or relicense OpenNord. This technical separation does not by
itself decide combined-work licensing; any proposal to bundle/distribute the
external decoder needs an owner/counsel licensing review first. No such bundle or
public distribution is part of this local implementation.

The envelope records decoder repository/revision/license, the decoded program,
all decoded parameters, and original bytes with SHA-256. These are local
provenance records, not authenticated attestations: a hand-edited JSON envelope
can make false decoder claims. The app validates structure/bounds/hash consistency
but cannot prove its decoded fields match the binary without running that decoder.
Unknown decoded fields remain in the retained envelope, even when the UI shows a
bounded parameter preview. No proprietary sound dependencies are generated.

## Mapping and limits

One `(engine kind, section A/B/C)` is one source, including inactive sections.
Samples, drawbars, oscillators and velocity zones do not create extra strips.
Both scene activations and all morph records remain in the envelope. A distinct alternate activation is imported into a separate patch. Dynamic scene switching and morph routing remain source metadata.
Base dB levels at or below zero map to amplitude, supported octave shifts and
sustain policy map to existing strip controls. Unverified pan scaling is retained.

Full-keyboard assignments are supported. Contiguous hard zones are prepared when
all three split points/activations are decoded, ascending and without crossfade.
The destination uses C4=60 and a split note as the first note of the upper zone.
That is an explicit adapter convention awaiting hardware boundary comparison,
not a measured Nord-equivalence claim. Partial split topology, disjoint/empty
masks, crossfades, unsupported levels/pan/transpose cannot silently become playable
full-range replacements: they remain unresolved descriptors and prevent explicit
replacement admission until a supported mapping exists.

All section effect parameters are retained at strip scope without activating an
unverified native substitute. The shared organ chain appears exactly once at
shared-bus scope. Organ rotary, Nord filters/envelopes, macros, external MIDI,
source DSP algorithms and shared sends remain unsupported playback translations.
Choosing a library replacement uses that instrument's existing settings, not an
invented Nord timbre or an automatically matched sound by name.

## Checks

Default `NordProgramTests` uses a synthetic decoded-envelope contract fixture and
generated EXS audio; it does not require the fork or vendor material. It covers
independent sections, splits/levels/activation, archive hashes, rejected malformed
or disjoint inputs, explicit shared definitions with independent strips, edits,
reorder, preset saving, reopen, and actual replacement sampler rendering.

The optional end-to-end decoder check generates an empty binary through the fork:

```sh
python3 Tests/test-nord-decoder.py --opennord /path/to/opennord /private/tmp/uwk-nord-decoder-check
UWK_OPENNORD_TEST_ENVELOPE=/private/tmp/uwk-nord-decoder-check/Generated.uwknord \
  python3 Tests/run-local-library.py . /private/tmp/uwk-nord-core NordProgramTests
```

The first command also checks invalid-source refusal, complete atomic publication
and preservation of existing output. No factory program or vendor audio is used.
Generated defaults have not been loaded on Nord hardware. Neither these tests nor
finite replacement audio proves the original Nord program's sound is reproduced.

Fresh recovery evidence: the fork generated an empty Stage 4 program, the bridge
exported all seven sections and shared organ processing, original binary bytes
and hashes matched, existing output stayed unchanged, and invalid input was
refused. The freshly built NordProgramTests also accepted that generated envelope.
The decoder and generated binary remain outside the application repository/bundle.

The consumer now separates non-rotary organ processing and the downstream rotary
into source descriptors with typed upstream section/bus IDs. Enabled piano/synth
To Rotary assignments are retained as source relationships. See
NORD-SOURCE-TOPOLOGY.md; those archived relationships do not activate native DSP.
