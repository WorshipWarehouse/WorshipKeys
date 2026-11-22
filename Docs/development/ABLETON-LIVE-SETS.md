# Selective Ableton Live Set import

Import Sounds → Ableton accepts `.als`, `.adg` and `.adv`. Choose the collected
sample folder, review independent sources and compatibility notes, then create a
patch with 1–15 explicitly selected instruments. Set preparation saves supported
instruments to the library without changing the active performance.

The bounded Live Set adapter reads the MIDI-track device-chain structure and
nested Instrument Rack branches. Each recovered Simpler/Sampler source becomes
one independently editable strip; internal sample/velocity zones stay in its
reusable definition. Static track/group/branch levels and a representable panner,
branch key ranges, saved source activation and supported sampler scalar controls
feed the existing conversion. Original compressed set bytes are retained as
`source.als`, with hashes and stable source/strip relationships. Presets retain
`source.adg`; file contents determine the format rather than the input extension.

Return/group/audio-track and master contexts stay nonplayable, with original
routing/processing archived rather than duplicated. Empty MIDI tracks do not
invent instruments. A whole drum rack remains one unresolved source until its
note ownership can be translated. Opaque device chains and unrepresentable track
controls remain silent descriptors; missing samples do not stop other sources.
Unselected sources and context remain in the saved report. Library duplicates
retain saved edits, and the reviewed source integrity is rechecked before assembly.

This is a selective instrument reconstruction, not a DAW session player. Clips,
arrangement, automation, macros, source MIDI routing, arm/monitor/solo behavior,
shared sends, source processors and opaque plugins are not executed. Static mixer
values use native amplitude/pan conventions whose response is not verified
identical to Live. Multiple nonzero serial panners, zone fades, non-full branch
velocity gates, drum routing and unknown group links remain unresolved. Native
instrument filters/modulation and source DSP still have their existing explicit
limitations. ALP packs have a separate explicit contained-preset/set choice in this workflow;
see ABLETON-PACKS.md for retention, audio resolution and bounded container support.
Source limits remain 16 MB compressed / 32 MB expanded XML, 100,000 nodes, depth64,
128 source/track bounds and the existing managed-copy budgets; unsafe XML/paths
are refused. This is not qualification of every Live version or set schema.

## Evidence and provenance

`AbletonLiveSetTests` generates original XML/gzip and audio fixtures: nested rack
splits, track/group/chain levels and pan, internal velocity zones, unsupported/missing
sources, drum/empty-track boundaries, exact compressed-byte retention, review,
independent edits/preset saving, reopen and actual split/stereo engine rendering.
The existing deconstruction/review/scalar-control tests run alongside it. Final
results and input hashes are recorded in ABLETON-LIVE-SETS-VALIDATION.json.

The original embedded set in the owner's authorized local pack was also parsed
using the fresh native module. It has zero recovered instrument sources, zero
playable definitions and two retained contexts. It must not produce a playable
patch. Only that small compressed set was extracted locally, outside the repository;
no vendor preset or sample payload was committed. The separate pack inspection
found thirteen rack presets and119 FLAC members; those require the upcoming pack
workflow rather than pretending that the empty set contains them.

Schema observations were cross-checked against the primary XML records in
[alsdiff's group record](https://github.com/krfantasy/alsdiff/blob/master/test/data/group_device.xml)
and [track record](https://github.com/krfantasy/alsdiff/blob/master/test/data/midi_track.xml).
Those records confirm the device-chain, branch, ZoneSettings and Panorama field
paths. No third-party implementation, fixture payload or plugin state was copied
into this project. The authored parser and generated tests remain independent.
[Ableton's rack manual](https://www.ableton.com/en/manual/instrument-drum-and-effect-racks/)
describes parallel chains and key/velocity/selector gating; it does not document
the serialized XML schema or establish native response equivalence.
