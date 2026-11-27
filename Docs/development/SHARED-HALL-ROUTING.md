# Strip routing and shared hall sends

Sound Settings → Routing & Sends exposes Main Output and Shared Hall Send for
playable external instruments. Both routes follow the strip's effects, pan and
performance fader. Turning Main Output off allows send-only playback; setting both
routes to zero is intentionally silent. Existing sessions default to main output
on and send zero, so no hall is silently added to imported sounds.

Every strip send reaches one shared native Large Hall at 100% wet, followed by one
return mixer into the existing master/limiter chain. It does not consume another
sound position or a tonic pad slot. Audio Settings → Shared Send Hall controls the
return level. The older Shared Hall Reverb control retains its existing built-in
engine blend; it is not the new auxiliary return. No source bus is automatically
flattened, cloned onto strips or relabeled as translated.

## Ownership, persistence and transitions

The fixed Shared Hall destination has the same identity across patches and
reusable instruments. ChannelSettings.audioRouting stores the strip's route;
SessionSettings.sharedHallReturn stores the shared return level. Both are bounded
and optional in old files. Session schema8 protects new routing semantics from
older readers; schemas1–7 remain readable. The legacy routingGroup text is retained
for data compatibility and is not treated as an executable route.

The shared nodes are attached only inside the existing graph transaction when the
first playable voice is installed. A failed first installation removes them
through the same rollback snapshot. Each voice owns its dry/send gain mixers;
retirement and disposal include both. Graph snapshots retain bus topology and
mixer controls. Initialization explicitly sets bus input unity and dry/send gains after node
connection, because native mixer initialization may replace earlier values; unattached
mixers are excluded from pre-install control snapshots. No new render callback,
render-thread allocation, locks or file I/O are introduced.

Routing edits change mixer gains without reloading instruments, rebuilding the
graph or releasing held notes. Existing shared tails may continue when one strip
is muted or removed, since the return also belongs to other contributors. Global
Panic clears the shared processor. Silence Previous clears it while preserving the
independent tonic path. Source-specific DSP state and hardware discontinuity
behavior are not established by an offline test.

Routing is a strip setting, like the existing filter/envelope settings. It is not
a new snapshot-routing automation feature. Stored reusable instruments retain
their route and reach the same named destination when selected again.

## Validation and limitations

StripRoutingTests uses original generated tones in native AVAudioEngine manual
rendering at48kHz stereo/512frames. It checks one shared processor destination,
dry/send-only/no-route audio, preview/Confirm/Discard, another unchanged strip,
post-fader send, return level, Panic, source identity, reusable presets, save/reopen,
graph restoration and injected graph-failure rollback. Silence Previous is measured
after2048frames of output-path flushing, with a residual gate below−100dBFS RMS;
the observed native-AU residual was approximately9.68e−7 RMS (−120.3dBFS). It is
not a claim of bit-zero or instantaneous hardware silence. The original bit-zero
assertion and the diagnostic isolation run remain recorded in local logs.

Original source buses, returns, sends and amounts remain in their compatibility
reports unless an adapter explicitly translates them. This single native hall
does not reproduce arbitrary Nord/MainStage/Ableton bus graphs, source reverb
algorithms or multiple independently processed source returns. Mapping those
requires source-backed routing evidence and an explicit review decision. No
source app or sample payload is shipped by this change.

See SHARED-HALL-VALIDATION.json for final checks and exact inputs. Physical device
latency, AU vendor-specific behavior, physical iPad operation and live-rig soak
remain separate qualification gates.
