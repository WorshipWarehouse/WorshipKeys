# Worship Rig tonic reference and gap map

Inspected 27 November 2026 at upstream commit
`261ea8d265e5004512eb499e4f3361834b787e91`.
Source: https://github.com/ryanmye/worship-rig

Read-only reference clone is outside this checkout. No upstream code, audio,
artwork or dependencies were added to the app. Upstream root LICENSE is GPL-3.0;
our existing MIT selection remains unchanged. Direct code incorporation requires
a separately reviewed licensing decision; behavioral requirements below can be
implemented independently. Sample notices are separately scoped in LICENSES.md.

## Tonic requirements from source

`app/js/views/edit/panels/drone.js` exposes Synth / My Pads, independent on/off,
level, brightness, movement, stereo width, and Key fade 1–20 seconds (default 4).
Optional song continuation, relative-major file fallback and experimental chord
follow are explicit controls. File mode disables chord follow.

`app/js/engine/drone.js` makes repeated same-key selection a no-op, crossfades
keys with equal-power gains, and adjusts incoming synth attack for short fades
to avoid a second attack envelope causing a large level dip. Current code uses
a bounded pool of six file players with a fade before stealing; older SPEC text
says four, so the inspected code is the stronger evidence. Media-file playback
and synth rendering are distinct paths, not just different names for one source.
The upstream behavior does not change our Panic contract: our Panic must silence
tonic as well as keyboard-held notes.

## Local status and next acceptance

| Surface | Current local evidence | Remaining work |
| --- | --- | --- |
| Looped user samplers | Existing eligibility, source names and native renders | Recheck real pad change from settings with the user |
| Key transitions | Uncommitted two-bank prototype passes overlap/cancellation/no-graph-churn tests | Align range/curve, test incoming attack and rapid-retarget behavior; user listening required |
| Brightness / shimmer | Prototype render test changes measured audio energy | Native slider interaction and listening recheck |
| Instrument selection | Direct picker and cached eligibility added locally | Native walkthrough and successful different-sound load |
| Built-in drone | Deliberately outside the selected sample-based scope | User chose existing sample sounds on 27 Nov; no new synth drone planned |
| Movement / width | Not exposed for tonic | Implement actual DSP controls, not display-only fields |
| Per-song continuation | Existing tonic patch-lock/global continuation behavior | Specify separate intended behavior before changing recall |
| Long pad-file folders | Current tonic uses supported managed sampler maps | Add explicit root mapping, streaming/loop boundaries and bounded admission before claiming support |
| Chord follow | No tonic chord follower | Optional later behavior; include split, voicing, held-note and release tests |

The Mac prototype artifact 0.55.0 (61) built successfully but has not replaced
the delivered build60. Seven focused native tests passed, including rendered
brightness/shimmer changes. These are prototype evidence, not the user's final
acceptance of Worship Rig-style behavior.

## Other useful gap candidates

- Physical-controller preference instead of listening indiscriminately to all
  virtual and hardware sources; preserve explicit device choices and hot-plug.
- Pedal polarity detection/inversion, separately tested from ordinary sustain.
- Per-controller touch calibration, separately stored from shared musical data.
- Bounded sample-memory/setlist preparation and versioned recovery backups.
- Clear sound-running/recovery status and a guided physical soundcheck.

These are candidates from inspected reference code/docs, not implemented or
closed local issues. Our current MIDI, recording, recovery, scenes and metronome
already have their own implementations and need acceptance comparisons before
adding duplicates. Upstream test reports do not qualify our app or hardware.

## Physical test status

Alesis USB / AudioBox 48 kHz / 512-frame notes, velocity, stereo and sustain passed
by user report on build60. Tonic test failed smoothness/control usability and
remains open. Calibrated capture wiring/offset is unknown; measured hardware
latency is pending. No eight-hour physical soak is claimed.

## Owner decision — sample-based tonic

The owner selected existing sounds with a small tonic playback engine, instead
of a new synthesizer. The implementation uses two prepared sample banks,
shared brightness/shimmer processing, bounded latest-root queuing, and an
adjustable equal-power transition. Incoming amplitude attack/release are prepared
in temporary sampler state so the bank fade shapes the transition; original
preset/sample files are unchanged. Supported looped instruments remain explicit;
non-looped/unsupported maps are refused rather than given guessed loop points.
