# Imported sound names

Imported strips use the actual sound/instrument name or source filename instead
of a split, track or engine-section label such as Lower, Higher or Piano A.
Filename spelling and case are preserved, with recognized format extensions
removed. A single multisampled instrument is not named after an arbitrary zone.

| Source | Display name evidence | Original label retained |
| --- | --- | --- |
| MainStage | Referenced EXS filename; selected converted instrument name; saved AU preset name; original CST filename when no named instrument is available | Channel name in the report and sourceChannelLabel component parameter; concert origins in the manifest/originalFileName |
| Ableton | Device/preset authored name; meaningful instrument chain name; a single instrument preset's authored name; unique audio filename; available track/container name | sourceLabel component parameter and unchanged original ADG/ADV/ALS bytes |
| Nord | Decoded piano-model/sample name; the actual explicitly selected replacement sound; original program filename when no dependency name exists | section component parameter, decoded parameters and unchanged original program/envelope |

The source instrument identity, split/key/velocity ranges, gain, routing and
processing do not change when a label changes. Two independently controlled
instances of the same source file may correctly share its name. Their IDs and
controls remain independent. Missing sounds retain the best available source
name and their compatibility status; a meaningful title is not proof of playback.

## Existing sessions and library entries

Setlist upgrade corrects an unchanged automatic role label using available sound
metadata or a unique source reference. Startup and successful setlist open,
import/share and recovery paths also consult retained source archives when the
saved metadata alone cannot identify a multisampled sound. Archive lookups verify
saved hashes, or authenticate an unused library source against its importer ID.
Ableton pack context remains part of that identity. MainStage v2 IDs bind both
channel bytes and declaring metadata; older IDs require an unambiguous match.
Changed archives cannot supply an authenticated replacement name.

Lookups reject unsafe archive roots, symbolic-link roots/documents, oversized documents and
unverified references. Each name-lookup pass has a 128 MB aggregate budget, with
a 16 MB document limit. If the source is missing, changed, ambiguous, over budget
or never recorded a usable name, the saved label is retained rather than inventing
one. Reimporting an available original uses the new naming policy.

Only unchanged automatic labels are migrated. A strip explicitly renamed away
from its recorded source label stays unchanged. Imported catalog entries are
updated only under known importer IDs and without replacing a different custom
layer name. Unrelated manually authored library entries stay unchanged. A marker
prevents a genuine source filename such as Lower.wav from later being interpreted
as a split label. Definitions, external-sound identities, snapshots, managed asset
filenames and original source bytes remain unchanged during name repair. Old
source labels stay in provenance metadata.

Catalog name repair uses the existing compare-before-commit transaction and
recoverable-file writer. Concurrent catalog edits or a write refusal retain the
previous catalog. Session names persist through normal validated saves; no session
schema bump is needed. Optional conversion-report originalFileName links derived
concert CST names to their original filenames.

## Verification scope

ImportedSoundNameTests uses original generated Grand Piano 3d and Warm Pad fixtures
across all three adapters, actual split-strip sampler audio, archived multisample
metadata, existing-session and unused-library repair, changed-source refusal,
custom-name preservation, stable identities/definitions, repeated upgrade,
setlist opening and unchanged original bytes. Related parser, conversion,
persistence, snapshot and library regressions verify the surrounding workflows.
These are generated fixtures, not redistributed piano or pad libraries.

A full run exposed a separate startup-message problem: a MIDI-service error could
replace the explanation that a session came from a newer app version. The MIDI
startup catch now preserves an existing recovery message. SessionSchemaVersionTests
injects that failure deterministically and checks that the newer session and its
previous copy remain protected.


The final native Mac walkthrough used a generated preset whose source chain labels
were Lower/Higher and whose source files were Grand Piano 3d.wav/Warm Pad.wav.
Both review and performance views displayed Grand Piano 3d/Warm Pad, including
keyboard-range accessibility descriptions. The saved session retained those names
and ranges. See IMPORTED-SOUND-NAMES-UI-VALIDATION.json. The original test fixtures
contain generated audio, not the named commercial instruments.


Final checks:157 passed,12 private-fixture skips,0 failures across159 Swift and
10 C entries. The initial full attempt stopped when Core MIDI client creation
failed in KeyboardPerformanceSettingsTests. That exact executable passed in
isolation with fresh data after the UI test app was closed; the remaining tests
completed against the unchanged compiled core. The original failure and retry
remain recorded. No service was restarted. The final unsigned universal Mac
artifact passes, and six focused naming/recovery/activation checks pass. See
IMPORTED-SOUND-NAMES-VALIDATION.json for exact inputs, outcomes and limitations.


## Arbitrary names and explicit role-like names

The policy has no Grand Piano 3d/Warm Pad special cases. A subsequent generated
regression checks36 distinct names in each of Ableton, MainStage and Nord, including
numbered variants, accents, Japanese, punctuation, XML escaping, Default, Lower,
Higher and Piano A. Explicit instrument/preset names are authoritative even when
they resemble a split label. Generic chain/track labels still remain provenance.
MainStage also retains a selected instrument filename that differs from its
authored channel label. All six focused naming/import regressions and the universal
Mac artifact pass. See IMPORTED-SOUND-NAME-GENERALITY.json for exact inputs.
