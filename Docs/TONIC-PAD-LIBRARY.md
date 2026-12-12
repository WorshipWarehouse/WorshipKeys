# Tonic Pad library selection

Tonic Pad can use an installed StageKeys Sampler sound without copying its sample assets. The picker separates eligible looped samplers from unsupported entries and reports the eligibility reason in place.

Selection is transactional:

- opening **Choose Sound** captures the current sound, selector mode and timbre;
- choosing an eligible row auditions it through the dedicated Tonic Pad channel;
- **Use Sound** persists the preview;
- **Cancel** restores the captured sound and selector state;
- failed loads restore the previous playable sound rather than silently substituting content.

An eligible sampler must provide sustainable looped coverage for MIDI notes 36–47 at normal velocity, or use the supported twelve-velocity timbre layout. Missing files, incomplete coverage, unsupported maps and Audio Units remain visible with an explanation but cannot be selected.

## Audio Units

Audio Unit-backed Tonic Pads are intentionally disabled. Enabling them requires a separate lifecycle design and regression coverage for held-note ownership, panic, patch transitions, state restoration, replacement, loading failure and stale asynchronous callbacks. Until those guarantees exist, an AU is rejected before the current Tonic Pad is changed.

## Import a folder of pad recordings

Open **Tonic Pad Settings → Import Pad Pack…** and choose the folder containing
one recording per chromatic key. End each filename with its key, for example
`Warm - C.wav`, `Warm - C#.wav` or `Warm - E♭.mp3`. Sharp and flat
spellings of the same note count as one key. A duplicate or missing key prevents
the pack from being added. Minor-key filenames require a separate decision about
which recording should represent a pitch class.

Import accepts WAV, AIFF, CAF, FLAC, MP3 and M4A. It preserves the original files,
copies the native sample formats into the managed library, and decodes MP3/M4A
to PCM CAF there. Recordings are limited to mono or stereo, 8–96 kHz, between
0.25 seconds and 20 minutes each, with a 6 GiB total audio payload limit.

Open **Choose Sound** to audition and select the completed pack. Import runs
while the current pad remains playable. The preset maps one recording at its
original pitch to each of MIDI notes 36–47 and loops it from beginning to end.
Sampler envelopes overlap release and attack when you change keys. Loop-point
quality depends on the source recording, so use material prepared for looping
if the boundary is audible. Pad gain, brightness, shimmer, Panic and Patch Lock
use the existing Tonic Pad controls.

## Worship Rig comparison

Reference inspected at [`853f378`](https://github.com/ryanmye/worship-rig/tree/853f378d879e07513087680b78a9bdc001cbe233).
Its [drone workflow](https://github.com/ryanmye/worship-rig/blob/853f378d879e07513087680b78a9bdc001cbe233/README.md#drone-pads)
provided the reference behavior for a keyed folder and a continuous change of root.
WorshipKeys implements that workflow in its own sampler and library. Worship Rig's
1.x app code is [GPL-3.0-only](https://github.com/ryanmye/worship-rig/blob/853f378d879e07513087680b78a9bdc001cbe233/LICENSE).
The native v2 branch at [`196c5c1`](https://github.com/ryanmye/worship-rig/tree/196c5c1f0556a5c474d54dcfdffb7259e020199d)
uses the [PolyForm Noncommercial license](https://github.com/ryanmye/worship-rig/blob/196c5c1f0556a5c474d54dcfdffb7259e020199d/LICENSE).
Its [sample licenses](https://github.com/ryanmye/worship-rig/blob/853f378d879e07513087680b78a9bdc001cbe233/LICENSES.md)
vary by source. This implementation uses original code and generated fixtures.

| Worship Rig behavior | Fit for WorshipKeys |
| --- | --- |
| Keyed recording folder | Implemented through one managed sampler preset, with an explicit library selection and fixed pitch per key. |
| Synth drone and independently faded voices | A native synth source and dedicated transition gains would fit the planned tonic source model. The imported preset uses its sampler envelopes for overlap. |
| Offline loop rendering and seam analysis | The native pad design identifies a stable portion of the recording, matches loop boundaries, and prepares the next key in the background. Apply these behaviors independently, preserving the sounding key until the replacement is ready and discarding superseded work. [Native pad design](https://github.com/ryanmye/worship-rig/blob/196c5c1f0556a5c474d54dcfdffb7259e020199d/native/docs/lanes/DRONEPAD-LANE.md) |
| Current and nearby song preloading with a retention budget | Useful for native setlist preparation that prioritizes the next patch and limits memory. Retained held notes and rollback resources need coordinated admission. |
| Device-specific touch calibration | A potential extension to the existing MIDI velocity controls. A profile belongs to a local device independently of the exported patch. |

The native branch also distinguishes preloading a setlist cue from activating
it. This fits the planned snapshot/setlist cue workflow. Keep keyboard notes
owned by their original source until they release, and budget retiring graphs
before making the cue audible. The [v2 release notes](https://github.com/ryanmye/worship-rig/blob/196c5c1f0556a5c474d54dcfdffb7259e020199d/docs/release-notes-2.0.md)
record which of those behaviors still lack hardware evidence.
