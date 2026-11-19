# MIDI connection and shared-pitch ownership

Refs #16. macOS first. This change starts from merged main `02d4087` and does
not include the graph-admission or startup work in PRs #47/#48.

## Reproduced defects

A generated CoreMIDI source changed unique ID while keeping the same endpoint.
MIDIInput continued resolving that endpoint to the old identity and never
released its prior ownership. The baseline regression failed with “Replacing a
source identity must release the old owner's notes”.

A second generated-input regression held pitch 60 from two sources/channels,
then released one owner. Store retained another held key, but offline Apple
sampler audio became silent: the final output sent a pitch-level note-off for
every logical key. The regression failed with “A surviving note owner must
remain audible”. These are virtual-source and generated-audio reproductions,
not physical controller observations or third-party sound comparisons.

## Runtime policy

CoreMIDI's opaque refCon now carries a monotonically increasing connection token.
Only live tokens resolve to owners on main. Disconnect, ignore, identity change
and stop revoke queued deliveries before ownership callbacks run. Tokens are not
reused on stop/start, and the live map retains no disconnected token history.
The receive thread never reads the main-thread connection dictionaries. The
opaque integer is never dereferenced as an object pointer. Packet timestamps
still use the existing driver-time conversion.

Logical key/source/channel ownership remains independent. At a final MIDI 1.0
pitch gate, the first owner opens the gate and supplies its velocity; subsequent
owners share it. Only the final owner closes it. A sole owner can still retrigger.
This applies to hosted/native rack voices, imported sampler branches and external
MIDI destinations. Layers sharing the same external destination/channel also
share its pitch gate. Separate destinations/channels remain separate.

No saved schema, DSP, render callback, graph transaction or startup path changes.
Connection maps and note-gate checks run on the control path. No new render-thread
IO, lock or allocation is introduced.

## Automated evidence

Extended existing default-gate programs; no optional private fixtures are needed:

- `MIDIInputTests`: actual generated sources, stable refresh, unique-ID replacement,
  delivery under the new identity, five stop/start cycles and ignore/reopen.
  A DEBUG-only deferred-delivery helper captures the same token as a receive
  callback and invokes production delivery after revocation, avoiding a race in
  the regression itself. Real CoreMIDI packets separately test the receive path.
- `PlugAndPlayTests`: two accepted sources and multiple channels own the same
  pitch; velocity-zero and ordinary note-off release only the correct owner.
  Identity replacement and unplug clear their note/pedal ownership while a
  surviving held owner remains audible. A generated native-preset branch also
  retains its shared pitch. Panic clears patch and tonic note intent, silences
  generated audio, and keeps sorted-key authored JSON and exact saved
  setlist/settings bytes.
- `ExternalMIDITests`: actual output bytes at a generated destination; two layers
  and another key share one channel/pitch. A CC ordering marker verifies no
  premature note-off; the final release sends one note-off.
- `MIDIAudioTimelineTests`: compose the production sequencer with sample-time
  mapping at 44.1/48/96 kHz. Authored pitches remain ordered across 120→60 BPM,
  gate-off precedes gate-on at a shared sample boundary, every generated key is
  released, and Panic leaves no pending deadline.

Existing MIDI FX, timer/lookahead, tempo-continuity, delivery-policy, controller,
program-change, pitch-bend, manual Stop and external-output tests remain relevant.
These tests do not establish actual wired latency or dispatch jitter.

## Local validation — 19 November 2026

The complete default library gate passed: **143 passed, 12 explicit private-fixture
skips, 0 failed** (145 Swift + 10 C programs). Final unsigned universal macOS and
existing simulator artifact gates passed, including content/license/document
metadata and simulator icon checks. Distribution and library-gate safety checks
passed. Private fixtures and physical hardware were not exercised.

The initial new persistence assertion used unsupported Setlist equality; corrected
it to sorted-key JSON plus exact saved-file comparisons. The initial generated
branch check redundantly changed sampler offline mode after engine initialization;
removed that invalid test setup. Final branch and full-library runs pass.

## Qualification and limits

MIDI 1.0 cannot distinguish independent same-pitch articulations on one channel.
Coalescing deliberately keeps the first gate/velocity while multiple owners hold
it; this is not MPE or MIDI 2.0 per-note ownership. The existing channel-wide CC64
and forced-release policy remains in place. Independent sustained owners across
forced releases require separate qualification; this change does not introduce
a per-source pedal engine, half-pedal or sostenuto support.

The main-thread timer and existing lookahead/delivery fallback remain unchanged.
Sample-time arithmetic and callback ordering are not an end-to-end hardware
latency measurement or a guarantee for arbitrary third-party Audio Units.

Record a physical wired run separately before qualification:

| Evidence field | Current result / required record |
| --- | --- |
| Revision and OS | Record exact tested revision, OS and architecture |
| Controllers | Model, firmware, USB/DIN route and source/channel filters: unmeasured |
| Audio route | Interface/driver, wired output, sample rate and buffer: unmeasured |
| Timing | Capture input timestamps and audio onset at 48 kHz, 128/256 frames; report distribution, worst case and capture method: unmeasured |
| Ownership | Repeated same pitch from two controllers, velocity zero, sustain, unplug/replug and Panic: virtual evidence only |
| Tempo/transport | Sequencer/arp tempo transitions and output ordering: deterministic evidence only |
| Stop and persistence | Verify no unintended audio restart or saved-session overwrite on the physical rig |
| Soak | Prolonged performance and stuck/non-finite note checks: unqualified |

Physical iPad work remains deferred. Simulator builds only guard shared code.
The owner has elected to wait to merge while GitHub's billing restriction denies
hosted runners. Keep required checks intact; local results do not make denied
hosted jobs green.
