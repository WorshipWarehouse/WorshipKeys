# Accessibility and visual-identity baseline

Issue #19 asks for StageKeys' own release visual identity with an audit of contrast, minimum
readable text, keyboard navigation, VoiceOver labels, touch targets, focus and scaling, and for
responsive evidence on Mac and physical iPad/iPhone. This record covers the measurable part of
that audit: the palette, text sizes and hit targets are now defined once, measured, and gated.
Interactive evidence (VoiceOver order, keyboard focus, rotation, split view) still needs a Mac and
physical devices — see [Not verified here](#not-verified-here).

## What changed

| Before | After |
| --- | --- |
| Palette literals lived in `StageTheme`; nothing could check them | `StageA11y.Palette` is the only definition; `StageTheme` renders it |
| Text as small as 8–10 pt in the mixer, transport, editors and import surface | Every themed size is clamped to **11 pt**; the 8–10 pt call sites were raised |
| Piano octave marker at 40 % black on the 88 % key (**2.74:1**) | 60 % black (**5.26:1**); the failing value stays in the test as a witness |
| No stated touch/pointer target, no record | 44 pt touch / 28 pt pointer constants, measured against the dense controls |
| Library rating stars in 17 × 28 pt boxes (**below** the 28 pt pointer minimum) | 28 × 28 pt with the pointer and 44 × 44 pt on touch; the 12 pt glyph is unchanged |

| Workspace strip (sustain, layer ranges, keyboard ranges) at a literal **30 × 28** box | Sized from `StageA11y.workspaceButtonTarget`: **44 × 44** touch, **30 × 30** pointer |
| Twelve dense controls at fixed **30–40 × 30–49** boxes (Tonic power and patch lock, sound settings and both effect bypasses, metronome, count-in, import, main menu, MIDI Learn close, library sort, number steppers) | Sized from `StageA11y.DenseControl`: at least **44 pt on touch**, the shipped box with the pointer |
| Contrast unmeasured | 9 audited text/background pairs asserted in a gated test |

## Measured contrast

Ratios are WCAG 2.1 relative-luminance values computed from the sRGB components the app renders,
including source-over compositing of translucent text and the 65 % button fill. They are not
screenshot samples: a screenshot adds display profile and gamma, which this Linux pass cannot
calibrate.

| Pair | Ratio | Required | Result |
| --- | --- | --- | --- |
| Primary label on the app background (white 90 %, `base`) | 15.12:1 | 4.5:1 | pass |
| Primary label on a panel (white 90 %, `panel`) | 12.34:1 | 4.5:1 | pass |
| Primary label on a raised surface (white 90 %, `raised`) | 8.38:1 | 4.5:1 | pass |
| Button label on the default button fill (white 90 %, `raised` 65 % over `base`) | 10.69:1 | 4.5:1 | pass |
| Selected button label (`base` on `selected`) | 10.22:1 | 4.5:1 | pass |
| Accent value text on a panel (`selected` on `panel`) | 8.19:1 | 4.5:1 | pass |
| Secondary label on a panel (white 60 %, `panel`) | 6.32:1 | 4.5:1 | pass |
| Piano octave label on a white key (black 60 %, key 88 %) | 5.26:1 | 4.5:1 | pass (was 2.74:1) |
| Selected key and Tonic root fill (`selected` on `base`) | 10.22:1 | 3:1 | pass |

The exported digests, reading order, colour values and ratios are asserted by
`Tests/StageA11yTests.swift`; `Tests/test-accessibility-audit.py` additionally fails when a view
renders `Text` below 11 pt or when `StageTheme` stops routing through the baseline.

## Layer accent text

The five layer identity hues carry fills, borders, icons and the rack-effects row label. Two do
not read as text on `panel`: blue measures **3.03:1** and purple **3.41:1**. Fills and icons keep the
original hue (blue still clears the 3:1 graphical-object minimum); text uses
`StageA11y.legibleAccent`, which raises the hue toward white by the smallest 5 % step that clears
4.5:1. The derivation is deterministic and asserted, so the identity hue and the rendered text
colour stay tied to one record.

| Layer | Identity hue on `panel` | Text colour on `panel` |
| --- | --- | --- |
| 1 amber | 7.59:1 | 7.59:1 (unchanged) |
| 2 green | 6.64:1 | 6.64:1 (unchanged) |
| 3 blue | 3.03:1 | 4.70:1 |
| 4 purple | 3.41:1 | 4.72:1 |
| 5 pink | 4.86:1 | 4.86:1 (unchanged) |

Layers past the five custom accents use the audited `selected` accent for text, because a system
colour's components cannot be measured from code.

Not measured: SwiftUI system colours (`.secondary`, `.tertiary`, `.primary`) and the audio-meter
gradients. System colours are resolved by the platform per appearance and cannot be sampled
without a running app; the one 9 pt `.tertiary` reading (`−∞` under each fader) was moved to
`.secondary` so it depends only on an increasing-opacity system style.

## Readable text sizes

`StageTheme.font(_:)` clamps through `StageA11y.fontSize(_:)`, so 8, 9 or 10 pt cannot render even
if a new call site asks for it. The call sites that were already below the floor were raised
explicitly, because `.system(size:)` bypasses the theme:

- Mixer and transport: "Tonic Pad", "Patch/Lock", "Play In", "Hear In", "Midi", "Audio 01–03",
  the rack-effects row, both dB readouts, and the rotary titles.
- Editors: effect/unit labels, the numbered slot badge, the output-note buttons, the EQ unit label.
- MIDI Learn: the target title and the `CC`/`Unassigned`/`Listening` status.
- Import: the `IMPORT FROM` heading and each source card's detail line.
- Snapshots: the beats/`Default` line.

Two dense readouts needed more room at 11 pt, so their columns widened: the Tonic fader column
44 → 52 pt and the layer dB column 45 → 52 pt, both with `lineLimit(1)`. The snapshot slot grew
28 → 34 pt to hold two 11 pt lines. These are the only layout dimensions changed; **the resulting
reflow has not been seen running** (see below).

### Documented exception

One line stays below the floor: the **piano octave marker is decorative and sized to the key width**
(`Text("C\(note/12-1)")` on the white keys). The key itself carries `.accessibilityLabel("C3")` and
`.isButton`, so the glyph is an orientation aid rather than the only source of the information,
and an 11 pt label would not fit the ~21 pt key at the default window width. Its contrast was still
raised to the audited 5.26:1. `Tests/test-accessibility-audit.py` checks this sentence exists here
before it allows the exemption.

## Touch and pointer targets

Constants: 44 pt for touch platforms, 28 pt for the pointer (`StageA11y.minimumTouchTarget` /
`minimumPointerTarget`), asserted in `StageA11yTests`.

Measured from the source at the audited surfaces, twelve dense controls shipped with a fixed box
narrower than 44 pt, and five of them were shorter than 44 pt as well. Every one cleared the 28 pt
pointer minimum, so the pointer keeps the shipped box and only the touch platform grows:

| Control | Source | Shipped | Touch (iPhone/iPad) | Pointer |
| --- | --- | --- | --- | --- |
| Tonic pad power | `PerformanceControls.swift` | 38 × 46 | 44 × 46 | 38 × 46 |
| Tonic patch lock | `PerformanceControls.swift` | 40 × 46 | 44 × 46 | 40 × 46 |
| Sound settings | `PerformanceControls.swift` | 34 × 45 | 44 × 45 | 34 × 45 |
| MIDI effect bypass | `PerformanceControls.swift` | 34 × 49 | 44 × 49 | 34 × 49 |
| Audio slot 1–3 bypass | `PerformanceControls.swift` | 36 × 49 | 44 × 49 | 36 × 49 |
| Metronome | `StageKeysApp.swift` | 38 × 44 | 44 × 44 | 38 × 44 |
| Metronome count-in | `StageKeysApp.swift` | 34 × 44 | 44 × 44 | 34 × 44 |
| Import sounds | `StageKeysApp.swift` | 30 × 36 | 44 × 44 | 30 × 36 |
| Main menu | `StageKeysApp.swift` | 40 × 36 | 44 × 44 | 40 × 36 |
| MIDI Learn close | `MIDIControlLearnView.swift` | 30 × 30 | 44 × 44 | 30 × 30 |
| Library sort | `SoundBrowser.swift` | 30 × 42 | 44 × 44 | 30 × 42 |
| Number steppers (`−`/`+`) | `SoundSettingsControls.swift` | 36 × 42 | 44 × 44 | 36 × 42 |

Each box now comes from the audited record: `StageA11y.DenseControl` holds the shipped size and
`StageA11y.denseWidth` / `denseHeight` apply the same 44 pt touch and 28 pt pointer minima, with
`StageA11y.touchTargetsApply` as the single platform switch. No view holds a threshold, and no
control can render smaller than the box that ships today. Glyphs, fills, spacing, labels and the
hit-tested regions are unchanged; the pointer layout is unchanged because the shipped size is what
a mouse keeps.

Two clusters absorbed the growth rather than moving: the mixer rows and the Tonic header place the
wider box beside a `maxWidth: .infinity` label, so a touch layout narrows those labels by 4–10 pt
instead of resizing the row. The transport bar (52 pt) and the library order row (70 pt) are
`HStack`s with no flexible spacer, so their contents compress inside the same height. **The
rendered result of either is not viewed here.**

Left alone deliberately, because widening them needs a reflow no Linux pass can see:

- The **snapshot card** (100 × 34) clears the touch minimum in width and fails it in height; raising
  it to 44 pt changes the strip height that sets the top bar's height.
- The **layer-range handles** (22 × 22 circles) and the **fader caps** are drag surfaces inside
  45-pt and 60-pt rows. Enlarging the circle changes the drawing, not only the hit box, so they keep
  their role as instrument surfaces rather than buttons.
- The **piano keys** (≈21 pt wide) are the instrument itself, not a set of targets to enlarge.

The library rating row was the one measured control below even the pointer minimum: five 12 pt stars sat
in 17 × 28 pt boxes, so a rating tap (and the hover preview) targeted a 17 pt-wide strip. Each star's
box now comes from `StageA11y.ratingStarTarget` — **28 × 28 pt** with the pointer, **44 × 44 pt** on
touch — while the drawn glyph stays 12 pt, because an icon is not a target. On macOS the row height is
unchanged and the five boxes grow from 85 to 140 pt wide; on iPhone/iPad the 220 pt-wide rating control and favorite action sit on their own
line below the full-width name, avoiding a 40 pt name column. The touch reflow
still requires a rendered device check. The rating stars and the dense mixer
buttons are the two open items for the device pass.

The workspace strip's three icon buttons (sustain, edit layer ranges, show keyboard ranges) were the
smallest interactive controls at a literal 30 × 28 box — exactly the pointer minimum and 14 pt short
of the touch minimum. They are now sized from `StageA11y.workspaceButtonTarget`: 44 × 44 on
iPhone/iPad and 30 × 30 with the pointer, including the entire selected fill.
The style adds no padding to these already-sized labels; glyph and strip spacing remain unchanged. The
strip sits beside a horizontally scrolling snapshot strip, so on a compact width the extra 42 pt
narrows that scroll area instead of pushing the rack wider. Hosted `builds (simulator)` compiles it;
the rendered result on a device is **not** viewed here.

## Reproduce

```bash
python3 Tests/test-accessibility-audit.py                  # floor, single palette, record
Tests/test-library.sh StageA11yTests                       # macOS: contrast + floors
python3 Tests/run-local-library.py . /private/tmp/a11y StageA11yTests
```

The baseline file imports only Foundation, so the same numbers can be compiled and asserted on
Linux without SwiftUI:

```bash
swiftc -O Sources/StageA11y.swift Tests/StageA11yTests.swift -o /tmp/a11y && /tmp/a11y
```

## Not verified here

This pass ran on Linux. The following remain open for the macOS/device review and are **not**
claimed as verified:

- Compiling the edited views (`StageKeysApp.swift`, `PerformanceControls.swift`, `Editors.swift`,
  `EqualizerEditor.swift`, `MIDIControlLearnView.swift`, `SoundImportView.swift`) — no SwiftUI or
  Xcode here; the Swift files were parse-checked only.
- Visual confirmation that the 11 pt labels and the widened fader/dB columns do not clip at
  1194 × 866, 1440 × 900, full screen, Mac split view, iPad landscape/portrait/split and iPhone
  compact widths.
- Dynamic Type and accessibility text scaling on iOS (`StageTheme.font` is a fixed custom font, so
  it does not grow; this is unchanged behaviour and still open).
- VoiceOver reading order and labels, keyboard focus order and `Tab` navigation, and Reduce
  Transparency/Increase Contrast behaviour.
- The twelve widened dense controls: no simulator or device screen was viewed. The mixer and
  Tonic labels lose 4–10 pt on touch, and the transport bar and library order row compress
  inside their heights; label truncation and the resulting spacing are unverified.
- The snapshot card’s 34 pt height, the layer-range handles and the fader caps are unchanged;
  the reflow of widening them is unverified.
- The workspace strip's 44 pt touch boxes: no device or simulator screen was viewed, so the
  resulting compact-width layout and the narrowed snapshot scroll area are unverified.

## macOS audit correction

The initial PR omitted StageA11y.swift from both committed Xcode targets, although the standalone library runner compiled it. It is now registered in both targets and the Python source audit is included in hosted processing CI. The 11 pt floor and 28 pt pointer threshold are project audit policies, not proof of universal readability or accessibility compliance. Ratios above cover selected source-color pairs, not every rendered state.

## Neutral performance palette — 27 November 2026

The current Churchfront-inspired dark ramp uses #121212 base, #1C1C1C panels,
#2E2E2E raised controls and #CAE7F9 selection. Values are adapted from SignalColor
at Churchfront Kit revision cc9f739 (Apache 2.0); scoped notices are bundled.
IBM Plex typography and the StageKeys icon remain in use. The older tables above
are historical witnesses, including the original blue/purple failures. Current
measured values from StageA11y.auditedPairs are:

| Pair | Current ratio | Required |
| --- | --- | --- |
| Primary label on the app background | 15.19:1 | 4.5:1 |
| Primary label on a panel | 13.95:1 | 4.5:1 |
| Primary label on a raised surface | 11.30:1 | 4.5:1 |
| Button label on the default button fill | 12.77:1 | 4.5:1 |
| Selected button label on the selection fill | 14.55:1 | 4.5:1 |
| Accent value text on a panel | 13.24:1 | 4.5:1 |
| Secondary label on a panel | 6.85:1 | 4.5:1 |
| Piano octave label on a white key | 5.26:1 | 4.5:1 |
| Selected key and Tonic root fill against the background | 14.55:1 | 3.0:1 |

All existing minimum contrast/hit-target/type floors remain enforced. The exact
new palette is pinned in StageA11yTests; the historic failing accent measurements
use their historic panel value rather than pretending that value is still current.
