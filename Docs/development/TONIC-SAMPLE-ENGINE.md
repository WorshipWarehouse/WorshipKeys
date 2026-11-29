# Sample-based tonic engine — 0.55.0 (62)

Build 71 changed the transition behavior described below. See the
[MainStage reference and current design](../SOURCE-EFFECTS-AND-TONIC.md#mainstage-tonic-player-reference).

The owner selected existing sample sounds rather than a new synth drone.
This change addresses the build60 physical soundcheck report of rough root
transitions and hard-to-use pad selection/brightness/shimmer controls.

Two fixed prepared sampler banks feed the existing tonic filter/shimmer chain.
A root change blends bank powers with a bounded control-thread fade; no file
reads or graph edits occur in the root-switch path. It is not a sample-accurate
hardware timing claim. Rapid requests retain only the latest root until the
current fade finishes, bounding voices and memory. The crossover range is
0.05–20 seconds, stored in optional session settings (legacy default 4 seconds).
It is a global transition setting, not an additional per-patch snapshot field.

Transient bank amplitude attack/release are shortened to avoid stacking the
sample's long attack with the bank fade. Only recognized amplitude envelopes
with positive sustain are accepted. Source preset/sample bytes and references
stay unchanged. Existing loop/key/velocity eligibility remains enforced;
arbitrary one-shots are not silently looped. The two banks are copies of a
sound, not two independently selectable layers. Brightness and shimmer edits
retain the bank gains. Power, Stop and Panic cancel queued/fading notes.

Tonic Settings now has ordinary labeled sliders and a direct pad-instrument
menu. Eligible sounds are cached when opening the editor instead of rescanning
all presets whenever a live parameter changes. Patch Lock still recalls the
captured state; toggle it off/on to capture a revised pad configuration.

Ten directly affected native checks passed: tonic crossfade/envelope/source
names, existing tonic behavior, Store, parallel routing, patch readiness,
snapshot lifecycle, live sound changes and session recovery. Render checks
measured brightness energy 0.79550 → 0.69503 and shimmer energy 0.81249 on the
synthetic fixture; these establish an audible-path change, not sonic parity.
Mac Release artifact and distribution gates passed. Schema and accessibility
portable gates passed. No full-suite or iPad qualification is claimed for this
revision. See the adjacent JSON for exact tests and log hashes.

In the packaged Mac UI, changing sliders updated their values immediately;
selecting String Horizon loaded and displayed it, and selecting Ambient
Foundation restored the previous sound. The baseline was restored to brightness
65%, shimmer 0%, crossover 4 seconds, tonic off. This is UI acceptance evidence;
the user's listening recheck remains pending. The separate rehearsal profile
and private instrument library are retained outside Git and the app bundle.

Worship Rig was read as a behavioral reference at its pinned commit in
WORSHIP-RIG-REFERENCE.md. No GPL source or sample content was copied into this
implementation. Physical latency and prolonged live-rig soak remain pending.
