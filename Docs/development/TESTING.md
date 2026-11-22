# Local verification

Use existing gates, not hosted CI:

```sh
python3 Tests/run-local-library.py . /private/tmp/uwk-unique-core
python3 Tests/test-session-schema.py
python3 Tests/test-library-gate.py
Tools/verify-release.sh mac /private/tmp/uwk-unique-mac
Tools/verify-release.sh simulator /private/tmp/uwk-unique-simulator
```

Build/output paths must be fresh and outside the checkout. Tests isolate app data
and generate original fixtures. See [LOCAL-VERIFICATION](../LOCAL-VERIFICATION.md)
and [RELEASE-CI](../RELEASE-CI.md) for private-fixture skip and artifact boundaries.
No network/hosted CI is required; never push, merge or change GitHub resources
without explicit permission.

LOCAL-001 initial focused tests: 3 passed, 0 skipped/failed. Final broad regression
and unsigned Mac/simulator artifact runs are pending as of this draft. Session
schema static gate (1–5) and test inventory gate pass. The new generated tests
exercise separate channel count, internal velocity groups, independent volume/
range settings, shared-bus exclusion, missing channels, explicit position limit,
source-to-layer duplication links, persistence, independent preset saving and
both sources' finite/non-silent real-engine output. No hardware latency, listening,
realtime dropouts, eight-hour soak or physical iPad qualification was performed.
