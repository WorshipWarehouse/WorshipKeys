# macOS rehearsal build 0.55.0 (60)

Local rehearsal delivery on 27 November 2026. This is a usable Mac build for
soundcheck, not closure of all compatibility or release issues.

## Changes

- Standalone saved sounds retain only their own downstream shared buses. Loading
  creates independent bus copies, remaps identities, removes exclusively owned
  previous buses, and preserves unrelated/mixed buses. Audition restores the
  previous graph on cancel. Unsupported Nord substitutions refuse to discard
  dependencies silently.
- Neutral dark panels and pale-blue selection are adapted from Churchfront Kit
  signal tokens; full scoped Apache license and NOTICE are bundled. No fonts,
  logo, SDK or other assets were imported.
- Optional generator creates five harmonic tonic instruments using bounded
  Psalm Stage waveform adaptations under BSD-3-Clause. Each is a stereo looped
  twelve-root instrument, not a five-layer editable synth. Generated audio is
  outside the source and application bundle.
- Tonic selector labels use actual sampler metadata, with numeric fallback when
  unavailable. MIDI startup retries once per second and explicit Stop cancels
  retry. The selected patch scrolls into view when opening/navigating a setlist.

## Verification

The default 184-entry core/C plan completed: **172 passed, 12 private-fixture
skips, 0 failed**. Six focused passes are reused from the same frozen source
core, and the remaining plan ran against that core without retry. See the
adjacent machine-readable record for entries and log hashes. Narrow native
checks cover graph save/load/replacement/audition, arbitrary tonic names and
MIDI startup recovery. Mac and simulator Release artifact gates passed using
the committed Xcode project. Portable gates and DSP ASan/UBSan suite passed.
The generator compiled, sixty generated root-key renders and an existing user
piano rendered through the native engine; private results remain outside Git.
The distribution gate passes for the checkout and copied application.

Earlier build59 batch attempts encountered a MIDIClientCreate assertion and a
Store OSStatus -304 failure; both binaries passed in isolation. Their original
logs remain under /private/tmp. The final build60 plan completed without these
failures; this does not prove native services cannot fail in prolonged use.

## Native walkthrough and private delivery

Packaged Mac app opened on the copied rehearsal profile. The selected Tomorrow
Rehearsal patch was visible, its piano loaded, Ambient Foundation was named in
Tonic Settings, and no strip Solo/Mute buttons were present. Audio Settings
reported AudioBox USB 96, Running, 48 kHz / 512 samples, limiter enabled, zero
invalid samples. Panic left tonic off, modulation zero and shimmer zero.
The AudioBox MIDI endpoint was detected; the previously reviewed Alesis USB
endpoint was offline. DIN operation is not inferred from endpoint detection.

The launcher, app, optional instruments and guide are in the ignored parent
LocalBuilds/UniversalWorshipKeys-20261127 folder. The launcher sets a separate
STAGEKEYS_DATA_DIR. Original user setlist/library/settings bytes were checked
unchanged during profile preparation; no private samples or profile are in Git
or the app bundle. The launcher's copied profile contains private user assets
and must not be distributed as part of a public app.

## Still required

Physical Alesis playing, pedal checks, calibrated hardware latency and prolonged
AudioBox/Alesis soak remain pending. iPad hardware, public signing/notarization,
unsupported source-engine conversion and sonic parity remain unqualified.
Review unresolved import rows; a retained source archive is not a playable
conversion. Use the included soundcheck procedure before live use.
