# Startup cancellation and route recovery

Refs #14. This macOS-first change preserves explicit Stop while an engine-start
attempt is preparing or finishing. It uses the existing Store startup generation;
it does not change the audio render callbacks, saved document format, retry policy
or graph-admission transactions tracked separately in #13.

## Reproduced failure and implementation

Against merged main `02d4087322358e1b6df3c9ca291fc1ecf741fd22`, an injected startup
callback calling `stopAudio()` and returning success caused `AudioController.start`
to continue starting the engine. Store then published Running despite Stop. The
new regression fails with “Stop during startup must prevent a running engine
(phase 0)”. This is a deterministic backend-callback reproduction, not evidence
that a particular physical interface produces that callback sequence.

AudioController now accepts a synchronous authorization predicate. Store supplies
its existing generation check. Authorization is checked before setup, after the
initial callback, after session setup, between prepare and start, and after the
completion callback. Revocation throws cancellation. Store ignores stale results;
if the current intent is Stopped, it stops any backend that completed late. A
newer Start owns its engine, so stale cleanup cannot stop or fail that attempt.

Current recoverable failures retain the existing three-attempt retry policy and
route-aware unavailable messages. An explicit later Start can retry. A pending
retry or route restart still checks its generation before starting. No lock,
file operation or new work is introduced on a render callback.

## Regression coverage

`AudioStartupRecoveryTests` now covers:

- Stop before engine start, after engine start, and with a late busy-output error;
  automatic Start stays disabled afterward, while explicit Start renders notes.
- Four cancelled route-recovery cycles alternating successful and failed late
  results. The same controller/rack stays owned, node/tail counts stay stable,
  pending instantiations and note ownership stay empty, and the saved setlist
  bytes remain identical. Explicit restart renders finite, nonzero audio.
- Stop followed reentrantly by a new explicit Start. Both a stale successful
  completion and stale failure preserve the newer running engine.

Existing tests also cover classified busy/format failures, bounded retries,
partial initialization cleanup, route recovery, deliberate Stop on wake, and
preservation of pad/click intent across unexpected recovery. They use original
generated fixtures and offline 48 kHz rendering. Stable owned-resource counts
are a bounded regression signal, not a general memory-leak or long-soak proof.

Run the focused check outside the checkout:

```sh
python3 Tests/run-local-library.py . /private/tmp/ukeys-startup-focused AudioStartupRecoveryTests AudioStartupTests
```

The full default library gate and unsigned macOS universal / simulator artifact
gates remain applicable. The simulator is a shared-code regression check, not
physical iPad qualification. No private samples or developer signing are required.

## Local validation — 19 November 2026

Final default library gate: 143 passed, 12 explicit private-fixture skips and
0 failures (145 Swift and 10 C programs). Final unsigned universal macOS and
simulator artifact gates passed, including content/license/document metadata
and simulator icon checks. Distribution and library-gate safety checks passed.
The first sandboxed attempts failed before reaching assertions because Audio
Unit service initialization was denied; the baseline reproduction and final
checks above used authorized access to local macOS audio services.

## Remaining qualification

Actual Mac interface unplug/replug, competing-device ownership failures, real
sleep/wake and prolonged live-use soak have not been established by the injected
matrix. Physical iPad recovery belongs to the deferred iPad phase. Hosted CI
must execute successfully before any merge; local success cannot replace a
workflow denied a runner by GitHub account billing restrictions.
