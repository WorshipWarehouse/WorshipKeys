# MainStage effects, Tonic Pad and optional libraries — 0.29

The MainStage processing preview now supports the observed Stereo Delay, SilverVerb and ClipDist parameter records. This is active native processing, not a claim of identical proprietary DSP. Original channel strips remain archived, and processor bypass flags still need independent decoding. Applying processing remains a reviewed editor draft; existing effects, levels and sample maps are preserved.

## Stereo Delay

Apple's local `Stereo Delay/CSParameterOrder.plist` identifies parameter 10 as Beat Sync, 11/13 as the left/right note denominators, 12/14 as percentage deviation, 15/16 as input routing, and 17–20 as signed feedback/crossfeed polarity. v0.28 incorrectly treated parameter 15 as a right sync flag. Synced duration is `4 / noteDenominator * (1 + deviation / 100)` quarter-note beats, and the current patch tempo converts beats to seconds. Factory preset pairs corroborate the percentage deviation: e.g. eighth note at −34% and half note at −34% produce proportional 220/880 ms saved times.

Crossfeed 6 routes L→R; 7 routes R→L. Each channel retains separate feedback, crossfeed, mix, filters, input selection and polarity. Input choices are Off, Left, Right, L+R and L−R; native sum/difference is normalized by one-half. The advanced imported controls expose those settings. Feedback magnitude sums are limited to 0.95 for bounded processing. Tempo-freeze is explicitly unsupported. Delay changes are immediate; original interpolation, routing gain law and filter response are not verified identical.

See [Apple Stereo Delay](https://support.apple.com/en-asia/guide/logicpro/lgcef18b892f/10.7/mac/11.0).

## SilverVerb and ClipDist

The local SilverVerb parameter-order metadata identifies Mix, Predelay, Reflectivity, Room Size, Density/Time, low/high cuts and modulation rate/intensity/phase. Their saved values drive a separate native four-comb/diffusion network. Predelay alignment, density-dependent tail energy, finite output and panic silence have generated-audio regressions. The native decay curve/comb topology is independent. Extended source Dry/Wet mode remains unmapped; legacy Mix controls the native dry/wet balance. Supported linear macros, including complementary dry/wet mix bindings, remain active.

ClipDist controls drive, highpass Tone, asymmetric nonlinear clipping, Clip Filter, dry/wet Mix, Sum Low Pass, high shelf and input/output gain. The native order follows the documented filter topology with an independent asymmetric soft-clipping curve. It does not reproduce Apple's exact spectrum or oversampling. Source units are retained in the imported control UI. Both new processors are available in imported racks; the observed Sunday Keys performance-effect picker keeps its existing list.

See [Apple SilverVerb](https://help.apple.com/logicpro/mac/9.1.6/en/logicpro/effects/chapter_11_section_6.html) and [Apple Clip Distortion](https://help.apple.com/logicpro/mac/9.1.6/en/logicpro/effects/chapter_3_section_2.html).

## Tonic Pad

The pad now has a remembered key, separate power behavior, live rotary Brightness/Shimmer/Volume, snapshot lock, imported instrument selection and persisted timbre. Re-selecting the active key keeps it playing. Brightness filters the signal. Shimmer uses the native pitch-shifted feedback reverb rather than re-triggering an extra octave note. The underlying pad stays held when shimmer changes.

A separately imported v1 tonic sampler is recognized from its verified twelve velocity-selected zones (keys 36–47, exact selector velocities 1–12). Its original Warm/Bright/Dark/Choir/Organ/Guitar/Strings/Pure/Evolving/Rev Piano/Simple/Classic timbres can play through the reserved tonic channel. Other imported pad instruments use ordinary velocity. Tonic-only instruments are browsed in Tonic Settings rather than the normal keyboard library, where the selector format would otherwise be silent at normal playing velocities. The built-in warm synth remains available without any sampled library.

Sunday Keys currently reports Demo Mode and blocks its tonic settings selector. The visible pad controls and previously verified v1 map inform this implementation; exact settings-modal/shimmer/crossfade parity and v2 tonic mapping remain unverified. Tests cover the library-free pad, repeated key selection, power memory, settings persistence and production routing of private v1 fixtures. Physical iPad runtime still requires device testing.

## Application/library separation

[StageKeys-Library](https://github.com/WorshipWarehouse/StageKeys-Library) is a separate private Git LFS repository containing installed sounds and original sound sources. It excludes personal setlists, session settings, ratings, backups and `pluginState` fields. Managed sampler references are portable; original audio/EXS/source patch bytes remain unchanged. Source presets retain authored instrument/effect settings needed to reproduce the sound; personal hosted-plugin snapshots are excluded.

The application has no submodule, build step or runtime network dependency on that repository. Import Sounds → Install a Separate Sound Library validates a selected pack's hashes, confines paths to its root, relocates and copies original samples, retains rack/MIDI/tag/level data and skips existing IDs. It never replaces the active setlist. Archived nonplayable MainStage entries stay in the backup and can be restored with its tool; the app installer adds playable sampler entries. The backup's restore tool writes only into an empty destination.

`Tools/check-distribution.py` rejects sampled assets in tracked app files or a built app bundle. The distribution workflow builds the app with no library checkout and checks the resulting bundle. The separate private backup is not a license to redistribute vendor sounds with a shipped product.

## Release validation

v0.29 passed all twelve library/import regression suites, native effect and stereo-delay audio regressions, and targeted final pad-selection preservation checks. Private fixtures exercised all twelve original tonic timbres and the Two Pianos processing chain. Release builds succeeded for universal macOS and the iOS simulator. The signed macOS release opened with the existing Testing patch, Steinway/SolaVerb, levels and imported Warm tonic selection preserved. Physical iPad playback and listening comparisons against Apple's proprietary processors remain outstanding.

The separate private backup contains 596 catalog entries and 4,390 hash-verified files. A fresh remote clone retrieved a sampler preset through Git LFS and verified its manifest hash. The app source and packaged bundle passed the no-sampled-assets distribution audit.

## v0.30 corrections

A fresh Sunday Keys walkthrough confirms separate Engage/Bypass, preset-name and Patch Lock buttons. Selecting a key while bypassed changes the selected key without engaging playback. Sunday Sounds' [Tonic guide](https://support.sundaysounds.com/article/3136-tonic) clarifies that Patch Lock captures settings for automatic recall when entering that patch; subsequent temporary changes do not overwrite the captured values. It does not globally prohibit snapshots from adjusting Tonic. v0.30 stores the pad instrument, selector, timbre, key, power, gain, brightness and shimmer on each patch. Unlocked patch selection preserves the tonic channel. Fade-time and pan parity remain outstanding.

The pad header now uses three separate button backgrounds with a saved-lock state. Key highlighting remains visible while bypassed. Brightness is a rotary tone control with a visible position arc, using an independent logarithmic 200 Hz–20 kHz low-pass response rather than attenuating nearly the entire pad at its low end. The exact Sunday cutoff curve remains unmeasured. The modulation wheel now has a persistent position mark, High/Low endpoints and its 0–127 value; the original app's wheel responds to vertical dragging but exposes no numerical CC1 value to accessibility. Our held-position gesture and incoming CC1 use the same binding.

Silver's feedback tank no longer applies amplitude-dependent soft clipping, and its diffusion uses actual 5.3/1.7 ms all-pass delay lines rather than one-sample states. SolaVerb/other native reverb tanks also preserve linear transients. ClipDist now applies Input Gain before the dry/wet split, uses bilinear one-pole filters for the documented 6 dB/octave stages, and uses antiderivative antialiasing for its independent asymmetric tanh transfer curve. Regression checks verify reverb proportionality, predelay alignment, density-dependent tails, ClipDist symmetry and dry-path input gain. These changes improve fidelity but do not establish proprietary DSP equivalence. See [Apple's Clip Distortion topology](https://support.apple.com/en-ae/guide/logicpro/lgcef1a8f334/10.7/mac/11.0).

Offline tests of the installed Steinway Grand Piano 2 original sample map exercise six-note chords at three velocities, with SolaVerb off/on, through the production output graph. At a −6 dB channel fader, the dry maximum peak is 0.516 and the SolaVerb maximum is 0.414; both remain finite with no observed digital clipping. This does not prove the user's live attack complaint is fully resolved: an A/B listening check on the connected keyboard is still needed. Original sample bytes, envelopes, saved patch effects and levels remain unchanged.

Final stress checks include twelve repeated six-note chords with sustain, with and without SolaVerb: output peaks were 0.889/0.891 after the protective limiter. A private original-tonic fixture remained audible after an unlocked patch change. Native Mac verification confirmed separate header buttons, bypassed key selection, saved/unsaved patch lock, preserved Steinway/SolaVerb and a wheel marker moving between 0 and 127. Universal Mac and iOS simulator release builds, source/bundle asset audit and targeted import regression checks passed. No original sample or installed library data was rewritten.

## v0.42 effects panels and modulation wheel

The installed Sunday Keys Halo Shimmer dialog and the supplied [Halo walkthrough](https://www.youtube.com/watch?v=NTVh2M_bJW0), [SolaVerb short](https://www.youtube.com/shorts/JvRcVWuZvP4) and [effects guide](https://support.sundaysounds.com/article/3140-effects) informed this update. Halo now groups Amount/Feedback/Size/Diffusion under Shimmer, Modulation/Quality/Low Cut/Tone under Character, and independent Dry/Wet vertical faders under Output. SolaVerb and imported SilverVerb also use grouped controls and separate output faders. Chorus, Overdrive and Bitcrusher have the same settings/output organization. Centered effect titles, square power buttons and plain numeric values replace more generic dialog controls. Existing preview/Discard/Confirm and preset behavior is retained.

Halo Quality is a new appended parameter. Existing nine-value settings remain valid and supply full quality, preserving their previous sound. Lower Quality averages and holds only the wet path at successively halved processing rates; the dry signal remains sample-identical. The source video describes this stepped wet-clock behavior, but the exact source thresholds and complete shimmer algorithm are unverified. StageKeys uses five halving steps. Tone remains a native Hz control; Sunday's percentage taper has not been measured. Delay's source-style panel and additional ping-pong behavior remain unfinished.

The modulation wheel now uses a recessed dark housing and moving, value-dependent rib shading, matching the observed low/high visual behavior more closely. The former floating position bar and visible High/Low/numeric labels are removed. Its held vertical-drag gesture, incoming MIDI CC1 binding and accessible 0–127 value are retained. Native inspection verified the wheel at zero/high/zero and the grouped Halo panel without confirming any personal patch edits.

## MainStage Tonic Player reference

Read-only inspection of the Tonic Sampler, Tonic Shimmer and Tonic Output
strips in the [Sunday Keys MainStage concert](https://github.com/WorshipWarehouse/Sunday-Keys-Mainstage)
at concert tree `5024802c62ee1325e1ac6d455b8ea107e0a2bfe6` confirmed the
following saved behavior.

- The player releases the previous notes and begins the new notes during the
  same root, timbre or voicing change. The saved voicing triggers one root
  note, with articulations selecting the sampled timbres. This establishes
  the MIDI trigger count. The harmonic contents of the recordings are unknown.
- The sampler's direct output and the separate shimmer return meet at the
  tonic output bus. The stored output strip includes gain control and
  multipressor presets. The source envelope curves and effect sound were
  not measured. The script and its sample assets are not needed to run Worship Keys.

Worship Keys keeps its open-fifth, major and minor voicings and adds Root
Only for user samples that already contain harmony. Three preloaded sampler
banks share one effects path. An idle bank begins the requested notes during
the current fade. When all banks are active, the quietest fades out over
50 ms before the newest pending request reuses it. Turning the pad on from
silence uses an attack of at most 350 ms. The crossover control still sets
the musical transition between active roots, voicings and timbres.

This is an independent transition design. The third bank uses another
sampler instance. The native shimmer processor remains shared across banks.

Build 72 defaults to the observed root trigger for unset voicings: MIDI
note 36 plus the selected semitone, at velocity 127. The reference chooses
timbres by articulation ID. Worship Keys uses its existing velocity slots for
legacy samplers that encode timbres that way. Saved voicings continue to
recall, and the open-fifth, major and minor options keep their existing velocity.
