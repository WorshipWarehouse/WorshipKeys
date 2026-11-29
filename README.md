# Worship Keys

Worship Keys is an independent native performance app for worship keyboardists. It builds on StageKeys and brings a live instrument rack, MIDI processing, audio effects, Tonic Pad, snapshots, and setlists to macOS. The repository also builds an iPhone and iPad target.

The app ships with an empty sound library. Import sounds you are authorized to use, add an installed Audio Unit, or route MIDI to external hardware or apps. Tonic Pad uses a sound you select. See [first-run setup](Docs/FIRST-RUN.md).

- [Original development blueprint](Docs/DEVELOPMENT-BLUEPRINT.txt)
- [Architecture, migration, and implementation backlog](Docs/UNIVERSAL-KEYS-FOUNDATION.md)
- [Provisional portable package specification](Docs/UNIVERSAL-KEYS-PACKAGE.md)
- [Independent Swift model prototype and tests](Proposals/UniversalKeys/README.md)

The project retains its StageKeys source history and licenses. Historical issue references belong to [WorshipWarehouse/StageKeys](https://github.com/WorshipWarehouse/StageKeys) unless the document identifies another repository.

## What it does

- **Live performance:** 15 sound positions, layered keyboard ranges, per-sound level controls, snapshots, setlists, and an on-screen keyboard.
- **MIDI:** connected-device routing, MIDI effects, sustain, modulation, MIDI Learn, and external MIDI destinations.
- **Sound processing:** native effects, supported Audio Unit instruments, and selected imported sampler instruments.
- **Selective conversion:** inspect and translate supported sampler/MainStage content while retaining source archives and reporting unsupported behavior rather than silently dropping it.

The app has substantial working functionality, but complete UI/DSP parity, unsupported synthesizers and processing chains, physical iPhone/iPad operation, hardware latency, prolonged live-use testing, and public distribution qualification remain incomplete or unverified. Read the [parity status](Docs/PARITY-STATUS.md) and [public-release checklist](Docs/PUBLIC-RELEASE-CHECKLIST.md) before relying on compatibility claims.

## Build and run

- Requires Xcode and Apple platform SDKs. The project targets macOS 13+ and iOS/iPadOS 16+.
- Open [`StageKeys.xcodeproj`](StageKeys.xcodeproj) in Xcode and choose `StageKeysMac` or `StageKeysMobile`. Physical-device installation requires your Apple development team.
- `project.yml` documents XcodeGen inputs; the committed Xcode project is authoritative for release builds.
- For local release verification on macOS, follow [`Docs/RELEASE-CI.md`](Docs/RELEASE-CI.md). Build artifacts must be placed outside the source checkout.
- See [`Tools/README.md`](Tools/README.md) for conversion tooling and its limitations. Import only content you are authorized to use; private and vendor sample libraries are not included in app distributions.

## Reverse-engineering and evidence

The repository records an evidence-led investigation of the accessible Sunday Keys 2.5.2 Mac app in Demo Mode, selected read-only app metadata, and user-authorized local formats. The work documented visible layouts and controls, examined bounded preset/file structures, then implemented independent behavior and compared it using generated fixtures, audio renders, hashes, and calibration data. Demo/Prime-restricted behavior remains unverified; no proprietary source recovery, entitlement bypass, or redistribution permission is claimed.

See the [deep UI audit](Docs/DEEP-UI-AUDIT.md), [sound-format inventory](Docs/SOUND-FORMATS.md), [MainStage conversion notes](Docs/MAINSTAGE-NATIVE.md), and [audio fidelity evidence](Docs/PIANO-FIDELITY.md). The records summarize the project evidence; they do not claim to reproduce an original ChatGPT transcript.

For coordinated model or specialist work, give each contributor a bounded question, allowed evidence, isolated files, and a requested output format. Useful independent roles include visible-UI observation, authorized-format analysis, one measurable DSP investigation, and skeptical evidence/licensing review. A coordinator should reconcile claims against source artifacts and reproducible tests. Model consensus is not evidence. See [`AGENTS.md`](AGENTS.md).

## Licensing and content

StageKeys-authored code and accompanying documentation are licensed under the [MIT License](LICENSE), selected by the project owner on 4 November 2026. The bundled copy is [`Licenses/StageKeys-MIT.txt`](Licenses/StageKeys-MIT.txt). See the [license decision and scope](Docs/PROJECT-LICENSE.md).

Existing component notices retain their stated terms and attribution:

- Airwindows CreamCoat: MIT — [`Licenses/Airwindows-MIT.txt`](Licenses/Airwindows-MIT.txt).
- EXS parser-derived implementation: MIT — [`Licenses/EXS-Parser-MIT.md`](Licenses/EXS-Parser-MIT.md).
- StageKeys DenseReverb: MIT; the existing scoped notice is retained — [`Licenses/StageKeys-Dense-Reverb-MIT.txt`](Licenses/StageKeys-Dense-Reverb-MIT.txt).
- IBM Plex Sans fonts: SIL Open Font License 1.1 — [`Resources/Fonts/OFL.txt`](Resources/Fonts/OFL.txt).

Keep required notices with distributions. Sunday Keys/Sunday Sounds libraries, presets, samples, artwork, and proprietary implementation are not StageKeys assets; a local copy, free download, or ability to import does not establish redistribution permission. See [distribution provenance](Docs/DISTRIBUTION-PROVENANCE.md) and [free-patch audit](Docs/FREE-PATCHES.md). StageKeys is independent and does not claim affiliation or endorsement.

## Project records

- [Parity status and implementation evidence](Docs/PARITY-STATUS.md)
- [Public release checklist](Docs/PUBLIC-RELEASE-CHECKLIST.md)
- [Release issue index](Docs/RELEASE-ISSUES.md)
- [Change history](CHANGELOG.md)
