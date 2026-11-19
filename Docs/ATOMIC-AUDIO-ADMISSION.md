# Atomic audio candidate admission — Universal Worship Keys #13

19 November 2026. Runtime work based on merged foundation `02d4087322358e1b6df3c9ca291fc1ecf741fd22`. macOS-first; simulator compilation is a shared-code check, not physical iPad qualification.

## Concrete failures and resulting behavior

A rejected sound operation used to call `finishGraphChanges` before rollback. That forward path restored the proposed samplers, replayed MIDI and restarted the engine even though preparation had already failed. A later rollback could restore the old document and unit, hiding the brief activation of an uncommitted candidate from tests that inspected only the final state.

The transaction now skips forward finalization after an operation error and restores only its prior graph. Forward restoration/restart failures still trigger rollback. Original operation errors retain their types; restoration, restart and rollback causes remain separately recorded in the existing redacted diagnostic.

Original sampler documents are retained through weak sampler references independently of the forward commit list. Forward finalization may filter its sampler list for the new graph; it must not lose the old instrument's document needed for rollback. Weak records are pruned with disposed nodes so they cannot keep a detached sampler alive past the stopped teardown boundary. Rollback reloads only samplers active in its original voice snapshot; missing files belonging solely to retired tails cannot poison otherwise valid active voices.

Rack generations are checked before attachment, after preparation and after candidate-ready/state callbacks. The AudioController also rechecks the document owner's admission predicate after state restoration. A cancellation or newer document revision during that phase rejects the candidate before activation and before Store commits its authored layer.

Cancellation used to suppress all error reporting, including a failed restart of the old graph. A cancelled operation whose rollback leaves the engine stopped now enters the existing explicit graph-recovery state. The UI stops claiming Running, note/pedal ownership is cleared safely, and manual Start rebuilds the retained document. Logical cancellation still does not preempt vendor instantiation; the existing backend ticket limit and recovery journal remain authoritative.

A newer fader/mute edit can invalidate the proposed layer while its state callback owns the candidate mixer. Store now reconciles the current retained document's controls after rejection, when that instrument is still available and running. It never commits the rejected proposal to achieve that reconciliation. A rendered level test verifies the newer fader value reaches the retained instrument rather than remaining only a visible model value.

## Generated regression evidence

`Tests/GraphAdmissionOrderingTests.swift` uses actual production Store/AudioController/rack paths and Apple `AVAudioUnitSampler` objects behind the existing generated instantiate hook. Synthetic 48 kHz sine fixtures are created only in isolated test data. The production graph runs in offline stereo manual rendering at 48 kHz with 512-frame blocks; output never reaches a physical device.

Observed failures before their respective corrections:

| Boundary | Failing observation |
| --- | --- |
| State/preparation failure | The rejected unit reached the engine restart hook before rollback |
| Cancellation plus rollback restart failure | Engine stopped while Store/UI still reported Running |
| Rack cancellation during state application | The cancelled candidate became the installed unit |
| Document predicate revoked during state application | Admission succeeded after its owner revoked authorization |
| Retired-source loss during rollback review | Reloading an inactive retired sampler stopped recovery of valid active voices |
| Newer Store fader edit during state application | Model showed the new level while measured retained-instrument output stayed at the previous level |

The final program checks repeated rejection without node/tail growth; original unit identity; exact session/settings bytes for rejected proposals; held and sustain-released note intent; tonic/click intent; finite nonzero isolated instrument renders; explicit stopped recovery and fresh-note playback after retry; inactive-tail restoration counts; and the rendered level of the latest authored fader edit. Saved JSON after a legitimate newer edit is compared semantically with the current authored document. Adjacent graph, AU commit, cancellation, tail, snapshot and sampler-disposal programs remain in the default gate.

Reproduce with a fresh directory outside source:

```sh
python3 Tests/run-local-library.py . /private/tmp/ukeys-admission-check \
  GraphAdmissionOrderingTests NativeGraphRollbackTests GraphCompletionFailureTests \
  AudioUnitCommitTests AudioOperationCancelTests PendingAudioUnitLoadTests \
  SamplerBoundaryRegressionTests NativeLoadFailureTests LiveSoundChangeTests \
  HeldNoteSoundEditTests ExternalGraphTailTests ReverbTransitionTests SnapshotLifecycleTests
```

## Review and qualification limits

This fixes production admission/error ordering and preserves current serialized formats, plugin identities and source assets. It does not replace the existing stop/reconnect/reload architecture with seamless concurrent graphs. Held-note intent is replayed; sample phase and every effect-tail buffer are not preserved by this evidence. Smooth live transitions, resource/latency budgets and long hardware soak retain their separate release gates.

The faults are deterministic generated boundary injections. They do not reproduce the still-unisolated natural intermittent AVFAudio `-1` trigger from the historical StageKeys issue, qualify arbitrary vendor state setters, establish crash containment or prove audible live performance. Real third-party AU behavior, physical routes, wired latency and physical iPad remain independently unverified. No private sound fixtures, factory sounds, signing or distribution are introduced.

## Local result after the final runtime edit

- Thirteen directly affected programs passed, with zero skips/failures.
- The complete default core gate passed **144 programs**, explicitly skipped **12 private-fixture programs**, and failed none (146 Swift + 10 C entries total).
- Unsigned Release artifact gates passed for universal macOS (arm64/x86_64) and iOS Simulator, including content, document-type and mobile-icon checks.
- Library-plan coverage, runner failure/skip tests, foundation-verifier safety tests, source distribution and whitespace checks passed.

Existing optional-fixture caveats remain: a private-piano check that prints PASS without its optional fixture is not private-piano coverage. Builds and generated/offline checks are not physical hardware qualification. The new graph program is included in the default core gate and will run in hosted CI with the production changes.
