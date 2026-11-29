# Worship Keys Mac rehearsal build 0.55.0 (67)

The performance window separates the show list, sound rack, and tonic pad on
wide screens. Settings and menus use the Churchfront Signal dark surfaces,
focus colors, and Figtree typography. The Worship Keys mark is original artwork
shared by the app icon and the main menu. The toolbar keeps tempo controls
for time-based effects. The audible click and count-in controls are removed
from the application UI. Older click settings stay readable for migration.

Tonic uses eligible looped library sounds. Open Fifth plays root, fifth, and
octave. Major and Minor add an upper third. The existing two-bank crossfade
blends successive chords and caps each bank's level for chord headroom. The
app prepares additional playable pitches and an envelope in temporary sampler
state, leaving the source preset and sample bytes intact. Each bank retains its
chord intent so graph rollback can replay it. Panic and Stop clear those intents.
The current root queue remains bounded to the latest pending change.

MIDI Learn is available directly on the performance screen. Dotted controls
can be selected, then their border becomes solid while listening. The app
learns assignable MIDI CC messages. Reserved CCs still have their existing
fixed routes. The mapping list covers additional targets and allows clearing
assignments. The effect detail screen exposes learnable effect parameters.

The standard import flow looks near the selected file for samples and runs
supported conversion without asking the player to choose effects. MainStage's
recognized strip processors move into the native rack in source order, with
translated macros. Supported Ableton sampler racks retain their native effects.
Decoded Nord programs select available strip approximations within the
supported slot limits. An entirely unresolved Nord patch is saved for review
and does not activate over the current performance. A pack or concert with
one usable member can proceed automatically. Multiple distinct performances
remain individually selectable. Missing, ambiguous, or unsupported sources
remain in the compatibility report. Raw Nord Stage 4 programs still require
the separate OpenNord decoder. Nord piano import is attack-only, and
proprietary engines, unavailable Audio Units, and unsupported shared routing
still require the original resources or supported replacements.

Portable show export preserves prepared strips, snapshots, and native routing.
The original source archives and their reports stay with the local show.
Sampler data travels separately in personal sound packs. A show matches
relocated sampler instances using the original managed basenames recorded by
the pack installer. An ambiguous alias stays unresolved. Plain sampler
presets with managed portable samples can be included in a personal pack.
Existing JSON shows and earlier personal packs remain readable.

## Verification

The 186-entry default core plan finished with 174 passes, 12 optional private
fixture skips, and zero remaining failures. The first batch stopped on a
startup-recovery assertion written for single-note tonic playback. The rest
ran against the same compiled core after the recovery tests were updated to
verify all three chord pitches. An earlier build exposed missing tonic note
intent during native graph rollback. The rollback and startup recovery tests
now cover the fix. The expanded MainStage, Ableton, and Nord automatic
workflow checks were rerun separately. Focused show and pack tests cover the
relocated preset path, effects, and original source report separation. The
tonic renders verify distinct chord tones in the audio, rather than only
checking the requested MIDI pitches.

On the copied rehearsal profile, build 65 showed dotted and solid MIDI Learn
outlines and accepted Major as a tonic voicing. Build 66 showed the three-panel
layout and AudioBox USB 96 running at 48 kHz with the saved 128-frame buffer.
Build 67 completes the toolbar mark sizing and tonic title wrapping. Only app
UI and artwork changed after the verified build 65 engine.

Build 67 passed the Mac and iOS Simulator artifact gates. The installed Mac
copy opened through the rehearsal launcher, recalled the selected patch and
AudioBox at 128 frames, and showed the scaled matching icon and full pad name.
Panic left the tonic off.

The full release qualification remains open. Private vendor fixtures,
physical chord transitions under playing load, USB reconnect, calibrated
latency, and prolonged live soak need separate evidence before Sunday use.

## Build 73 rehearsal verification

The Mac performance workspace uses the full window width. The top controls
use the available space for the mode selector and Master fader. The snapshot
buttons grow across the rack, with Capture and keyboard controls kept visible
at the right edge. The verification window showed all five snapshots at
1920 × 1080. The far-right snapshot recalled and Notes opened in full screen.

The unsigned universal Mac and iOS Simulator release artifact gates passed.
The default native regression plan completed with 175 passes, 13 optional
fixture skips, and zero failures. The suite reused the build 72 verification
core because build 73 changes the performance view and build number. That view
is outside the verification core.

On an isolated generated show, the running Mac app selected AudioBox USB 96
at 48 kHz and 512 frames. The 30-second software output tap captured the pad
and screen-keyboard sequence. Peak was approximately −42.9 dBFS. There were
zero clipped or non-finite samples, and the final second after Panic was
silent. This capture establishes app output on the selected route.

The existing rehearsal show preflight found six saved instrument references,
all present. Its saved buffer preference was 128 frames. An offline pass
loaded the show and rendered both patches with active local sound. Four
saved patches had no active local sound. The saved rehearsal show and its
library were read in place. The playback check used an isolated session.

The highest-priority outstanding gates are the Alesis and AudioBox soundcheck
with the actual service show, calibrated wired MIDI-to-audio latency and an
eight-hour soak ([#37](https://github.com/WorshipWarehouse/UniversalWorshipKeys/issues/37)).
Clean-Mac installation and release evidence remain open
([#39](https://github.com/WorshipWarehouse/UniversalWorshipKeys/issues/39)).
The current layout and snapshot checks contribute evidence to
[#26](https://github.com/WorshipWarehouse/UniversalWorshipKeys/issues/26) and
[#27](https://github.com/WorshipWarehouse/UniversalWorshipKeys/issues/27).
GitHub Actions on the hardware qualification PR reported a billing or
spending-limit block before jobs started
([run](https://github.com/WorshipWarehouse/UniversalWorshipKeys/actions/runs/44582768184)).
