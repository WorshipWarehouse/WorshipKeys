# Foundation baseline — F01 / Universal Worship Keys #11

18 November 2026. Current execution policy is **macOS first**. This is an inventory and reproducible engineering baseline, not a performance-qualified release. The supplied development blueprint remains long-term product context; physical iPad development is deferred to [UKEY-011](https://github.com/WorshipWarehouse/UniversalWorshipKeys/issues/41) and is not a macOS acceptance dependency.

## Revision and build authority

Baseline: `1950dafef022c83905515825a6eb7f2affe89d9a` in Universal Worship Keys. This preserves legacy StageKeys history through `16a363a`. The baseline branch changes only test tooling and documentation; existing app code, persisted formats, DSP, product identifiers, project file and license bytes are retained.

The committed `StageKeys.xcodeproj` is authoritative. `project.yml` is an input inventory, not permission to regenerate the project. The app still identifies itself as StageKeys. Schemes are `StageKeysMac` (macOS 13+) and `StageKeysMobile` (iOS/iPadOS 16+, inventoried only). Swift language mode remains 5.0. macOS artifacts require arm64 and x86_64 slices, unsigned Release, with library-free content and document-type gates.

Proposed preservation tag: `foundation/macos-baseline-2026-11-18` at the baseline SHA above, subject to owner review. No tag is created and the proposed tag does not mean live-performance qualification.

## Architecture and ownership inventory

| Boundary | Current authority / existing implementation | Next change must preserve |
| --- | --- | --- |
| Scene and user actions | `StageKeysApp.swift`, `Store.swift`, SwiftUI views | Store orchestration, staged editing, active versus authored state |
| Performance data | `Models.swift`, `ChannelSettings.swift`, `SnapshotMorph.swift` | UUIDs, 15 layer positions, snapshot state and declared fades |
| Audio orchestration | `AudioController.swift`, `ExternalInstruments.swift` | Graph generation/ownership, cancellation, failure rollback and note release |
| Native/hosted processing | `BuiltinEffectUnit.swift`, `ImportedAudioGraph.swift`, `StageKeysSampler.swift` | Dedicated compression/EQ, three audio FX slots, sampler/AU state and existing order |
| Real-time DSP | `Synth.c/.h`, `CreamCoat.c`, `Bridge.h` | Stable C/Swift ownership, bounded callbacks; no render-thread I/O/locks/allocation |
| Musical events | `MIDIInput.swift`, `MIDIFXProcessor.swift`, `MIDIAudioTimeline.swift`, `ExternalMIDIOutput.swift` | Input/note ownership, timestamps, sustain, disconnect and Panic semantics |
| Import inspection | `MainStagePatch.swift`, `MainStageProcessing.swift`, `EXSNative.swift`, Nord sources | Source bytes and reports, supported subsets and essential omission reporting |
| Library and recovery | `SetlistLibrary.swift`, `SoundLibrary.swift`, `SessionSettings.swift` | Last valid state, atomic persistence, explicit missing dependencies |
| Portable/private artifacts | `LibraryBackup.swift`, `SamplerInterchange.swift`, `SetlistShare.swift`, `AssetDigest.swift` | Exact asset hashes, source archives distinct from playable conversions |
| Proposed canonical model | `Proposals/UniversalKeys` | Independently testable contract; not linked into app and not an installed `.ukpack` implementation |

Observed audio pipeline order must be checked in source before refactoring: existing hosted graphs include source gain → compressor → filter → EQ. The blueprint's filter-before-compressor order is a behavior/migration decision, not a free architectural cleanup. Existing tonic state selects one sound; the independent five-source tonic pool remains roadmap work. Existing remote implementation branches are not merged baseline functionality.

## Persistence and import inventory

| Representation | Current version/authority | Preservation requirement |
| --- | --- | --- |
| Sessions/setlists | `SetlistSchema`: reads 1–4, current 4 | Validate first; pad short legacy arrays to 15; refuse future versions without overwrite |
| Sound library | Codable `[LibrarySound]`, `SoundLibrary.validate` | Preserve identity, imported references and optional metadata; no fabricated schema bump |
| Settings | `SessionSettings` Codable defaults | Preserve device identity and user choices; isolate test directories |
| Recovery | `RecoverableSessionFile`, `.previous` and retained damaged copies | Never replace good recovery data with corrupt/future data; explicit recovery |
| Private library pack | `stagekeys-private-library`, manifest version 1 | Listed dependency hashes and source bytes; optional pack is never app content |
| Personal archive / setlist share | `PersonalSoundArchive`, `SetlistShare.swift` | Existing extension, bounds and transaction semantics remain authoritative |
| Native sampler interchange | Apple sampler property list plus referenced samples | Preserve opaque Instrument/zone state, relink originals and verify bytes |
| Canonical instrument / `.ukpack` | Proposed version 1 | Not a replacement for legacy formats until reviewed migration/admission work lands |

MainStage, Ableton, Nord and AU states are not interchangeable sound assets. Existing parsing, decoded samples or finite audio do not establish complete synthesis/effect/routing or sonic compatibility. Unsupported source features stay in the report/archive and must not be silently represented as playable native equivalents.

## Provenance and content inventory

Retain exact root `LICENSE` and identical `Licenses/StageKeys-MIT.txt` (MIT for StageKeys-authored work). Retain Airwindows MIT, EXS parser MIT, scoped StageKeys dense-reverb MIT, Drawbar BSD-3-Clause, DaisySP MIT, Signalsmith DSP MIT and IBM Plex SIL OFL notices. The baseline verifier hashes each tracked input and refuses missing notices or differing authored MIT copies. It does not infer vendor redistribution rights or replace a provenance review.

No factory sounds are bundled. Musical C synthesis and generated test fixtures do not authorize exposing factory voices in product code. `Tools/check-distribution.py` checks source and built artifacts; this is a name/content-marker backstop, not proof that every possible private file has been identified. Private samples, plugin binaries/state, setlists and vendor content must stay out of source, CI uploads and distributions. A stale starter-audio row in the legacy provenance document was corrected to agree with current source and first-run policy.

## Reproduction and evidence tool

Run from any working directory:

```sh
python3 /path/to/UniversalWorshipKeys/Tests/verify-foundation.py \
  --output /private/tmp/ukeys-foundation-new-run
```

The default invokes existing distribution, independent-model, full library, unsigned Mac artifact, reverb sanitizer and parser-corpus gates. Each gets its own log and exit status in `baseline.json`; full library results retain passed/skipped/failed counts. No application data or optional private-fixture settings are inherited. Compiler caches and generated content go outside source. Existing evidence directories and checkout/symlink-alias output paths are refused. No release signing/upload occurs.

The `foundation-baseline` GitHub Actions job runs the five verifier safety/evidence tests whenever the verifier or its existing library-plan inputs change. This is an additional test integration; existing app Release gates remain unchanged.

For a scoped run, for example after only a proposal-model change:

```sh
python3 Tests/verify-foundation.py \
  --output /private/tmp/ukeys-foundation-model-run --checks distribution model
python3 Tests/test-foundation-baseline.py
```

The report records whether all of this tool's default commands were selected; a partial run is not the complete baseline. The parser command alone is not the complete hosted processing job. Additional Python regression programs can be run individually as listed in `.github/workflows/distribution.yml`. A successful exit does not turn skipped fixtures into exercised tests. Toolchain/OS/architecture, baseline commit, tracked-input hashes and working-tree dirtiness are recorded. Local full logs may contain build paths; review/redact before any external publication. Do not commit those logs or private paths as fixture data.

## Local results and outstanding gates

Results are recorded after the final tool edits below. Local evidence directories are temporary and are not permanent verification artifacts; reproducible commands and summarized outcomes accompany the PR.

Physical wired-MIDI latency, actual interface routes, prolonged performance soak, supported Mac resource limits, reference listening and clean-device install remain unverified. These retain their own Mac issue acceptance requirements. Physical iPad evidence is separately deferred, not fabricated or used to block Mac closure. Signing, notarization and distribution remain outside this assignment.

Measured local outcome: Apple Silicon arm64, macOS 27.2, Xcode 27.2 (27B52), Swift 6.4.2, SDK 27.2. The existing default core plan contains 43 shared source entries, 145 Swift tests and 10 C tests.

| Check | Result |
| --- | --- |
| `Tools/verify-release.sh mac <external-dir>` | Passed unsigned Release, arm64 + x86_64, bundle/content/notices and document-type checks |
| `python3 Tests/run-local-library.py . <external-dir>` | 143 passed, 12 explicitly skipped, 0 failed (complete 155-test default plan) |
| All 22 `Tests/test-*.py` programs, each invoked with Python | Passed; includes the five new baseline safety/evidence cases |
| `Tests/test-reverb.sh` | Passed existing AddressSanitizer/UndefinedBehaviorSanitizer gate |
| Independent proposal package (`swift test`, temporary caches) | 5 XCTest cases passed; proposal only, not runtime integration |
| Final baseline verifier unit checks and scoped distribution invocation | Passed; scoped reports explicitly mark the default gate set incomplete |

The twelve skips are optional private piano/EXS/MainStage/installed-sound fixtures; no vendor-fixture coverage is claimed. `PianoHeldNoteTests` also has a known optional-fixture caveat: an existing PASS without that fixture is not private-piano validation. Core tests are native arm64 execution; universal artifact compilation does not execute x86_64 tests. Existing SDK/API deprecation warnings remain distinct from build failures. No physical audio route, hardware latency, long soak, iPad device or distribution checks were performed.
